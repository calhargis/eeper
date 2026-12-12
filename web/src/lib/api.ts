// Same-origin API client. All calls go to /api/v1 behind the edge proxy; the
// httpOnly session cookie is sent automatically.

export type User = { id: number; username: string; role: string };
export type SystemStatus = { first_boot_required: boolean; version: string; lite?: boolean };
export type Camera = {
  id: number;
  name: string;
  codec: string;
  width: number;
  height: number;
  enabled: boolean;
  has_audio: boolean;
  online: boolean | null;
  last_checked: string | null;
};

// Every API request is bounded. A bare fetch() has NO timeout: on a connection that died
// without closing — the normal case on a phone that slept, switched Wi-Fi↔cellular, or had
// its VPN/tunnel re-established — the request goes into a black hole and the promise never
// settles, neither resolving nor rejecting. That is what left the app frozen on "Loading"
// with no way out but clearing website data. Aborting turns that hang into a rejection the
// caller can see, retry, and recover from.
const REQUEST_TIMEOUT_MS = 10_000;

function rawApi(path: string, init?: RequestInit): Promise<Response> {
  // Respect a caller-supplied signal; otherwise bound the request ourselves. Built from
  // AbortController rather than AbortSignal.timeout() so older Safari is covered too.
  const controller = init?.signal ? null : new AbortController();
  const timer = controller ? setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS) : null;
  return fetch(`/api/v1${path}`, {
    ...init,
    signal: init?.signal ?? controller?.signal,
    headers: { 'content-type': 'application/json', ...(init?.headers ?? {}) },
  }).finally(() => {
    if (timer) clearTimeout(timer);
  });
}

// A single in-flight refresh, shared by all callers: concurrent 401s must NOT each rotate
// the refresh token — the server's family reuse-detection would treat that as a replay and
// revoke the whole session. Dedupe so exactly one /refresh runs per burst.
let refreshInFlight: Promise<boolean> | null = null;
function refreshOnce(): Promise<boolean> {
  refreshInFlight ??= rawApi('/auth/refresh', { method: 'POST' })
    .then((r) => r.ok)
    .catch(() => false)
    .finally(() => {
      refreshInFlight = null;
    });
  return refreshInFlight;
}

// A 401 on these means bad credentials or would loop — never try to refresh.
const NO_REFRESH = /^\/auth\/(login|refresh|logout|totp)/;

// The API client. On a 401 (the 15-minute access token expired), transparently mint a
// fresh one from the long-lived refresh cookie and retry once — so a signed-in session
// lasts as long as the refresh token (30 days) without the user signing in again.
export async function api(path: string, init?: RequestInit): Promise<Response> {
  const res = await rawApi(path, init);
  if (res.status !== 401 || NO_REFRESH.test(path)) return res;
  const refreshed = await refreshOnce();
  return refreshed ? rawApi(path, init) : res;
}

export async function detail(res: Response, fallback: string): Promise<string> {
  try {
    const body = (await res.json()) as { detail?: unknown };
    // Our HTTPExceptions set `detail` to a string; FastAPI request-validation (422)
    // errors set it to an array of objects — only surface a genuine string message.
    return typeof body.detail === 'string' ? body.detail : fallback;
  } catch {
    return fallback;
  }
}

export async function fetchStatus(): Promise<SystemStatus> {
  const res = await api('/system/status');
  // Check the status before parsing: a proxy error page or a 5xx would otherwise blow up in
  // res.json() with an opaque parse error. Callers treat a throw here as "server unreachable".
  if (!res.ok) throw new Error(`status ${res.status}`);
  return (await res.json()) as SystemStatus;
}

export async function fetchSession(): Promise<User | null> {
  const res = await api('/auth/session');
  return res.ok ? ((await res.json()) as User) : null;
}

// Change the signed-in user's password. The server re-checks the current password,
// enforces the length policy, logs out other devices, and rotates this session's
// cookies — so the caller stays signed in. Throws with a friendly message on failure.
export async function changePassword(currentPassword: string, newPassword: string): Promise<void> {
  const res = await api('/me/password', {
    method: 'POST',
    body: JSON.stringify({ current_password: currentPassword, new_password: newPassword }),
  });
  if (!res.ok) throw new Error(await detail(res, 'Could not change the password.'));
}

export async function fetchCameras(): Promise<Camera[]> {
  const res = await api('/cameras');
  if (!res.ok) throw new Error(`could not load cameras (${res.status})`);
  return (await res.json()) as Camera[];
}

// Whether a standalone host microphone is available to listen to independently of a
// camera. Failures degrade to "no mic" — the room-listen control just stays hidden.
export async function fetchAudioAvailable(): Promise<boolean> {
  try {
    const res = await api('/audio');
    if (!res.ok) return false;
    return ((await res.json()) as { available: boolean }).available;
  } catch {
    return false;
  }
}

// ── M2.4: nudge events + notifications ────────────────────────────────────────

export type EventItem = {
  id: number;
  ts: string;
  camera_id: number;
  type: string;
  value: string;
  previous_value: string | null;
  confidence: number;
  clip_id: number | null;
  // 'pending' means a clip is still being produced; 'failed'/'skip' are terminal (no clip
  // will ever arrive). Rendering must distinguish them or the UI promises a clip forever.
  clip_status?: 'skip' | 'pending' | 'promoted' | 'failed';
};

export type NotificationPreferences = {
  push_enabled: boolean;
  quiet_hours_enabled: boolean;
  quiet_hours_start: number; // minutes-of-day
  quiet_hours_end: number;
  timezone: string;
};

export async function fetchEvents(limit = 100): Promise<EventItem[]> {
  const res = await api(`/events?limit=${limit}`);
  if (!res.ok) throw new Error(`could not load events (${res.status})`);
  return (await res.json()) as EventItem[];
}

export async function fetchVapidKey(): Promise<string> {
  const res = await api('/push/vapid-key');
  if (!res.ok) return '';
  return ((await res.json()) as { public_key: string }).public_key;
}

export async function savePushSubscription(sub: PushSubscriptionJSON): Promise<void> {
  const res = await api('/users/me/push-subscriptions', {
    method: 'POST',
    body: JSON.stringify(sub),
  });
  if (!res.ok) throw new Error(`could not save subscription (${res.status})`);
}

export async function deletePushSubscription(endpoint: string): Promise<void> {
  const res = await api(`/users/me/push-subscriptions?endpoint=${encodeURIComponent(endpoint)}`, {
    method: 'DELETE',
  });
  if (!res.ok) throw new Error(`could not remove subscription (${res.status})`);
}

export async function fetchPreferences(): Promise<NotificationPreferences> {
  const res = await api('/users/me/notification-preferences');
  if (!res.ok) throw new Error(`could not load preferences (${res.status})`);
  return (await res.json()) as NotificationPreferences;
}

export async function updatePreferences(
  patch: Partial<NotificationPreferences>,
): Promise<NotificationPreferences> {
  const res = await api('/users/me/notification-preferences', {
    method: 'PATCH',
    body: JSON.stringify(patch),
  });
  if (!res.ok) throw new Error(`could not save preferences (${res.status})`);
  return (await res.json()) as NotificationPreferences;
}

// ── M3.1: sensor devices ──────────────────────────────────────────────────────

export type DeviceKind = 'mmwave' | 'pir' | 'thermal' | 'other';

export type Device = {
  id: number;
  name: string;
  kind: string;
  enabled: boolean;
  online: boolean | null; // null until the node's first reading arrives
  last_seen_at: string | null;
};

// The pairing response — the node's MQTT identity, returned ONCE. The password is
// never stored server-side or echoed again, so the UI must surface it immediately.
export type PairedDevice = Device & {
  mqtt_username: string;
  mqtt_password: string;
  topic_prefix: string;
};

export async function fetchDevices(): Promise<Device[]> {
  const res = await api('/devices');
  if (!res.ok) throw new Error(`could not load devices (${res.status})`);
  return (await res.json()) as Device[];
}

export async function pairDevice(name: string, kind: DeviceKind): Promise<PairedDevice> {
  const res = await api('/devices', { method: 'POST', body: JSON.stringify({ name, kind }) });
  if (!res.ok) throw new Error(await detail(res, 'Could not pair the device.'));
  return (await res.json()) as PairedDevice;
}

export async function unpairDevice(id: number): Promise<void> {
  const res = await api(`/devices/${id}`, { method: 'DELETE' });
  if (!res.ok) throw new Error(await detail(res, 'Could not unpair the device.'));
}

// ── M3.3: fused sleep/wake timeline (the Tonight scrubbable track) ─────────────

export type FusedSegment = {
  start: string;
  end: string;
  sleep: 'sleep' | 'wake';
  arousal: 'calm' | 'distressed';
  is_open: boolean;
};

export type SleepSession = { started_at: string; ended_at: string | null };

export type TonightTimeline = {
  start: string;
  end: string;
  segments: FusedSegment[];
  sessions: SleepSession[];
};

export async function fetchTimeline(): Promise<TonightTimeline> {
  const res = await api('/fusion/timeline');
  if (!res.ok) throw new Error(`could not load the timeline (${res.status})`);
  return (await res.json()) as TonightTimeline;
}

// ── M4.1: sleep trends ────────────────────────────────────────────────────────

export type TrendNight = {
  night: string;
  sessions: number;
  total_sleep_s: number;
  wakes: number;
  longest_stretch_s: number;
};

export type TrendWeek = {
  week: string;
  nights: number;
  total_sleep_s: number;
  avg_sleep_s: number;
  wakes: number;
  longest_stretch_s: number;
};

export async function fetchTrendsNightly(): Promise<TrendNight[]> {
  const res = await api('/trends/nightly');
  if (!res.ok) throw new Error(`could not load nightly trends (${res.status})`);
  return (await res.json()) as TrendNight[];
}

export async function fetchTrendsWeekly(): Promise<TrendWeek[]> {
  const res = await api('/trends/weekly');
  if (!res.ok) throw new Error(`could not load weekly trends (${res.status})`);
  return (await res.json()) as TrendWeek[];
}

// ── M4.2: pulse-ox (optional, insights-only) ──────────────────────────────────
// Every pulse-ox view surfaces the accuracy caveat. Trend context only — never a
// vital-sign readout or alarm.

export type PulseOxStatus = {
  profile_enabled: boolean;
  acknowledged: boolean;
  enabled: boolean;
  disclaimer_version: string;
};

export type PulseOxDisclaimer = {
  version: string;
  text: string;
  accuracy_caveat: string;
  safe_sleep_url: string;
};

export type PulseOxTrendPoint = {
  hour: string;
  hr_avg: number;
  samples: number;
};

export async function fetchPulseoxStatus(): Promise<PulseOxStatus> {
  const res = await api('/pulseox/status');
  if (!res.ok) throw new Error(`could not load pulse-ox status (${res.status})`);
  return (await res.json()) as PulseOxStatus;
}

export async function fetchPulseoxDisclaimer(): Promise<PulseOxDisclaimer> {
  const res = await api('/pulseox/disclaimer');
  if (!res.ok) throw new Error(`could not load disclaimer (${res.status})`);
  return (await res.json()) as PulseOxDisclaimer;
}

export async function acknowledgePulseox(version: string): Promise<PulseOxStatus> {
  const res = await api('/pulseox/acknowledge', {
    method: 'POST',
    body: JSON.stringify({ version }),
  });
  if (!res.ok) throw new Error(await detail(res, 'could not acknowledge'));
  return (await res.json()) as PulseOxStatus;
}

export async function fetchPulseoxTrend(): Promise<PulseOxTrendPoint[]> {
  const res = await api('/pulseox/trend');
  if (!res.ok) throw new Error(`could not load pulse-ox trend (${res.status})`);
  return (await res.json()) as PulseOxTrendPoint[];
}

// ── recording controls (admin toggle the recorder reads) ─────────────────────

export type RecordingSettings = {
  recording_enabled: boolean;
  storage_target_id: string;
  updated_at?: string | null;
};

export async function fetchRecordingSettings(): Promise<RecordingSettings> {
  const res = await api('/recording/settings');
  if (!res.ok) throw new Error(`could not load recording settings (${res.status})`);
  return (await res.json()) as RecordingSettings;
}

/** Partial update — omitted fields are left untouched by the server. Admin-only. */
export async function updateRecordingSettings(
  patch: Partial<Pick<RecordingSettings, 'recording_enabled' | 'storage_target_id'>>,
): Promise<RecordingSettings> {
  const res = await api('/recording/settings', { method: 'PATCH', body: JSON.stringify(patch) });
  if (!res.ok) throw new Error(await detail(res, 'Could not save recording settings.'));
  return (await res.json()) as RecordingSettings;
}

/** One place recordings may be written, as the server observed it just now. `mounted`,
 * `writable` and the byte counts are live measurements, not configuration — a disk that has
 * been unplugged is still listed, with `error: 'not_mounted'`. */
export type StorageTarget = {
  id: string;
  label: string;
  path: string;
  mounted: boolean;
  writable: boolean;
  total_bytes?: number | null;
  free_bytes?: number | null;
  error?: string | null;
};

export type StorageTargets = { selected_id: string; targets: StorageTarget[] };

export async function fetchStorageTargets(): Promise<StorageTargets> {
  const res = await api('/recording/storage-targets');
  if (!res.ok) throw new Error(`could not load storage targets (${res.status})`);
  return (await res.json()) as StorageTargets;
}

/** Presence-gated streaming. `reason` explains a dark screen so the UI can say WHY rather
 * than showing a blank frame: `no_presence` is the only one that means the camera is off on
 * purpose — `unknown`, `unavailable` and `disabled` all mean it is still live. */
export type StreamGating = {
  enabled: boolean;
  available: boolean;
  streaming: boolean;
  reason: 'streaming' | 'no_presence' | 'override' | 'disabled' | 'unavailable' | 'unknown';
  override_until?: string | null;
  presence: {
    available: boolean;
    present?: boolean | null;
    stale?: boolean;
    last_seen?: string | null;
    confidence?: number | null;
  };
};

export async function fetchStreamGating(): Promise<StreamGating> {
  const res = await api('/streaming/status');
  if (!res.ok) throw new Error(`could not load streaming status (${res.status})`);
  return (await res.json()) as StreamGating;
}

/** Admin-only: turn presence gating on or off. */
export async function updateStreamGating(enabled: boolean): Promise<StreamGating> {
  const res = await api('/streaming/settings', {
    method: 'PATCH',
    body: JSON.stringify({ enabled }),
  });
  if (!res.ok) throw new Error(await detail(res, 'Could not save the setting.'));
  return (await res.json()) as StreamGating;
}

export type ApiToken = {
  id: number;
  name: string;
  scopes: string[];
  created_at: string;
  last_used_at: string | null;
  revoked: boolean;
};

/** Admin-only: the signed-in admin's API tokens. The Apple TV app signs in with one. */
export async function fetchApiTokens(): Promise<ApiToken[]> {
  const res = await api('/tokens');
  if (!res.ok) throw new Error(await detail(res, 'Could not load TV access.'));
  return (await res.json()) as ApiToken[];
}

/** Admin-only: create a token for a TV. It carries the "view" scope only, which the server
 * holds to reading plus "Start anyway", so it can watch and listen but not change settings
 * or the account. The plaintext token is in this response and never again. */
export async function createTvToken(name: string): Promise<ApiToken & { token: string }> {
  const res = await api('/tokens', {
    method: 'POST',
    body: JSON.stringify({ name, scopes: ['view'] }),
  });
  if (!res.ok) throw new Error(await detail(res, 'Could not create the token.'));
  return (await res.json()) as ApiToken & { token: string };
}

/** Admin-only: revoke a token. The TV using it is signed out on its next request. */
export async function revokeApiToken(id: number): Promise<void> {
  const res = await api(`/tokens/${id}`, { method: 'DELETE' });
  if (!res.ok) throw new Error(await detail(res, 'Could not revoke the token.'));
}

/** "Start anyway" — any member may watch an empty crib on purpose. */
export async function startStreamAnyway(minutes = 30): Promise<StreamGating> {
  const res = await api('/streaming/override', {
    method: 'POST',
    body: JSON.stringify({ minutes }),
  });
  if (!res.ok) throw new Error(await detail(res, 'Could not start the stream.'));
  return (await res.json()) as StreamGating;
}

export async function stopStreamOverride(): Promise<StreamGating> {
  const res = await api('/streaming/override', { method: 'DELETE' });
  if (!res.ok) throw new Error(await detail(res, 'Could not stop the stream.'));
  return (await res.json()) as StreamGating;
}
