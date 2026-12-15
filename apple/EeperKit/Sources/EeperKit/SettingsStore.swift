// SPDX-License-Identifier: MIT

import Foundation

/// What the app remembers between launches, apart from the token.
public protocol SettingsStore {
    /// The eeper address that was signed in to, as `EeperClient.address(of:)` gives it.
    var host: String? { get nonmutating set }
    /// The camera chosen in the menu.
    var camera: Int? { get nonmutating set }
}

/// The settings in UserDefaults, under "host" and "camera". The Apple TV app has both saved
/// under these names: changing them would make every installed TV ask to sign in again.
public struct DefaultsSettingsStore: SettingsStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var host: String? {
        get { defaults.string(forKey: "host") }
        nonmutating set { defaults.set(newValue, forKey: "host") }
    }

    public var camera: Int? {
        get { defaults.object(forKey: "camera") as? Int }
        nonmutating set { defaults.set(newValue, forKey: "camera") }
    }
}
