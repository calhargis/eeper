<script lang="ts">
  // TV access: create and revoke the tokens the Apple TV app signs in with.
  //
  // A TV has no good way to type a password and a two-factor code, so it signs in once with
  // a token instead. The token carries only the "view" scope, which the server holds to
  // reading plus "Start anyway" (server/eeper/api/dependencies.py), so a TV can watch and
  // listen but cannot change settings or the account. It is shown exactly once, here,
  // because the server stores only its hash.
  //
  // Only "view" tokens are listed: an admin may also hold integration tokens with other
  // scopes, and this card must not offer to revoke those by mistake.
  import { onMount } from 'svelte';
  import { createTvToken, fetchApiTokens, revokeApiToken, type ApiToken } from '$lib/api';

  let tokens = $state<ApiToken[]>([]);
  let loaded = $state(false);
  let name = $state('Apple TV');
  let busy = $state(false);
  let err = $state('');
  let created = $state<{ name: string; token: string } | null>(null);
  let copied = $state(false);
  let confirmId = $state<number | null>(null);

  const active = $derived(
    tokens.filter((t) => !t.revoked && t.scopes.length === 1 && t.scopes[0] === 'view'),
  );

  async function load(): Promise<void> {
    try {
      tokens = await fetchApiTokens();
    } catch (e) {
      err = e instanceof Error ? e.message : 'Could not load TV access.';
    } finally {
      loaded = true;
    }
  }

  onMount(() => {
    void load();
  });

  async function create(e: SubmitEvent): Promise<void> {
    e.preventDefault();
    err = '';
    copied = false;
    busy = true;
    try {
      const t = await createTvToken(name.trim() || 'Apple TV');
      created = { name: t.name, token: t.token };
      await load();
    } catch (ex) {
      err = ex instanceof Error ? ex.message : 'Could not create the token.';
    } finally {
      busy = false;
    }
  }

  async function copy(): Promise<void> {
    if (!created) return;
    try {
      await navigator.clipboard.writeText(created.token);
      copied = true;
    } catch {
      // Clipboard refused (an older browser, or no permission): the token stays on screen,
      // selectable, so it can still be copied by hand.
      copied = false;
    }
  }

  async function revoke(id: number): Promise<void> {
    if (confirmId !== id) {
      confirmId = id; // first tap asks; the second tap revokes
      return;
    }
    err = '';
    busy = true;
    try {
      await revokeApiToken(id);
      confirmId = null;
      await load();
    } catch (ex) {
      err = ex instanceof Error ? ex.message : 'Could not revoke the token.';
    } finally {
      busy = false;
    }
  }

  function when(iso: string | null): string {
    if (!iso) return 'never used';
    return `last used ${new Date(iso).toLocaleString()}`;
  }
</script>

<section class="card" data-testid="settings-tv-access">
  <h2>TV access</h2>
  <p class="hint">
    The eeper app on Apple TV signs in with a token instead of your password. A token can watch,
    listen and use Start anyway, but cannot change settings. Revoke it here if a TV is lost or
    replaced.
  </p>

  {#if created}
    <div class="created" data-testid="tv-token-created">
      <p class="created__title">Token for {created.name}</p>
      <code class="token" data-testid="tv-token-value">{created.token}</code>
      <div class="actions">
        <button type="button" class="btn btn--primary" onclick={() => void copy()}>
          {copied ? 'Copied' : 'Copy'}
        </button>
        <button
          type="button"
          class="btn btn--ghost"
          data-testid="tv-token-done"
          onclick={() => (created = null)}>Done</button
        >
      </div>
      <p class="hint hint--small">
        This is the only time it is shown. On the Apple TV, open eeper and paste it into the sign-in
        screen. Your iPhone's keyboard can paste into the TV.
      </p>
    </div>
  {:else}
    <form class="create" onsubmit={(e) => void create(e)}>
      <label>
        Name
        <input class="input" bind:value={name} maxlength="100" data-testid="tv-token-name" />
      </label>
      <button
        type="submit"
        class="btn btn--primary btn--block"
        disabled={busy}
        data-testid="tv-token-create">Create sign-in token</button
      >
    </form>
  {/if}

  {#if loaded && active.length > 0}
    <ul class="list" data-testid="tv-token-list">
      {#each active as t (t.id)}
        <li>
          <span class="list__text">
            <span>{t.name}</span>
            <span class="hint hint--small">{when(t.last_used_at)}</span>
          </span>
          <button
            type="button"
            class="btn btn--ghost"
            disabled={busy}
            data-testid="tv-token-revoke-{t.id}"
            onclick={() => void revoke(t.id)}
            >{confirmId === t.id ? 'Tap again to revoke' : 'Revoke'}</button
          >
        </li>
      {/each}
    </ul>
  {/if}

  {#if err}<p class="err" role="alert" data-testid="tv-token-error">{err}</p>{/if}
</section>

<style>
  .card {
    margin-bottom: var(--sp-4);
  }
  h2 {
    font-size: var(--fs-sm);
    text-transform: uppercase;
    letter-spacing: 0.04em;
    margin: 0 0 var(--sp-3);
    color: var(--text-muted);
  }
  .hint {
    margin: 0 0 var(--sp-3);
    color: var(--text-muted);
    font-size: var(--fs-sm);
  }
  .hint--small {
    margin: 0;
    font-size: var(--fs-xs);
  }
  .create {
    display: flex;
    flex-direction: column;
    gap: var(--sp-3);
  }
  .created {
    display: flex;
    flex-direction: column;
    gap: var(--sp-3);
  }
  .created__title {
    margin: 0;
    font-weight: 700;
  }
  .token {
    display: block;
    padding: var(--sp-3);
    background: var(--surface-2);
    border: 1px solid var(--border);
    border-radius: var(--r);
    font-size: var(--fs-sm);
    overflow-wrap: anywhere;
    user-select: all;
  }
  .actions {
    display: flex;
    gap: var(--sp-2);
  }
  .list {
    list-style: none;
    margin: var(--sp-4) 0 0;
    padding: 0;
    border-top: 1px solid var(--border);
  }
  .list li {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: var(--sp-3);
    padding: var(--sp-2) 0;
    min-height: var(--tap);
  }
  .list__text {
    display: flex;
    flex-direction: column;
    min-width: 0;
  }
  .err {
    margin: var(--sp-3) 0 0;
    color: var(--danger);
    font-size: var(--fs-sm);
  }
</style>
