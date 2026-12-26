# onboarding Specification

- **Last changed by:** changes/archive/2026-12-26-sign-out

## Purpose
A new user's first steps: the branded Keycloak sign-in and registration, the app's sign-in screen and its failure messages, the key setup screen that registers the device before the conversation list, and the error screens shown when the app cannot start or its keys cannot be loaded.

## Requirements
### Requirement: Branded sign-in
Keycloak SHALL serve Cloak's login theme, with its logo, for the `cloak` realm.

#### Scenario: Login page uses the Cloak theme
- **WHEN** the realm's login page is requested
- **THEN** it is rendered with the Cloak theme

#### Scenario: Login page shows the logo
- **WHEN** the login page renders
- **THEN** it shows the Cloak logo

### Requirement: Key setup screen
After sign-in the app SHALL show key setup until the device is registered, and SHALL offer a retry when registration fails. When registration succeeds but the stored keys are missing or cannot be loaded, the app SHALL show a fixed error screen that says the encryption keys couldn't be loaded and to restart the app, and SHALL NOT show the underlying error.

#### Scenario: Setup reaches ready
- **WHEN** registration succeeds
- **THEN** the setup screen reaches ready

#### Scenario: Failed setup shows failed
- **WHEN** publishing the keys fails
- **THEN** the setup screen shows failed

#### Scenario: Retry after failure reaches ready
- **WHEN** the user retries after a failure and registration succeeds
- **THEN** the setup screen reaches ready

#### Scenario: Unloadable keys after setup show the key error
- **WHEN** registration succeeds but the stored keys are missing or cannot be read
- **THEN** the app shows the key error screen, saying the encryption keys couldn't be loaded and to restart the app

### Requirement: Launch error screen
When the app cannot start, because its build configuration is missing or invalid or its local encrypted database cannot be opened, it SHALL show a fixed error screen that names which of the two failed and what to do, and SHALL NOT show the underlying error. A database whose key no longer exists can never be opened, so the app SHALL delete it and start with a new one instead.

#### Scenario: Missing configuration shows the configuration error
- **WHEN** a build configuration value is missing or invalid at launch
- **THEN** the launch error screen says the build is not configured, without opening the local database

#### Scenario: Unopenable database shows the storage error
- **WHEN** the configuration is valid but the local encrypted database cannot be opened at launch, or its key cannot be read
- **THEN** the launch error screen says local storage is unavailable and to restart the app

#### Scenario: Database without its key is replaced
- **WHEN** the app launches with a database file but the Keychain has no key for it
- **THEN** the file is deleted and the app starts with a new, empty database

### Requirement: Sign-in screen
The app SHALL start one Keycloak sign-in at a time from its Sign in button, SHALL always have Keycloak ask for
credentials, and SHALL go on to key setup only when the account may use this device. A cancelled sign-in SHALL show no
error and SHALL clear an earlier one; a failed sign-in SHALL say whether the device is offline, the sign-in service is
unavailable, or sign-in failed for another reason, and SHALL NOT show the underlying error's text. The screen SHALL also
say when an earlier sign-in has ended, and when the device holds another account's messages.

#### Scenario: Successful sign-in goes on to key setup
- **WHEN** sign-in succeeds for the device's owner, or on a device with no owner
- **THEN** the sign-in is handed on for key setup once
- **AND** no error is shown

#### Scenario: A second tap while signing in is ignored
- **WHEN** Sign in is tapped again while a sign-in is running
- **THEN** no second sign-in starts

#### Scenario: Cancelled sign-in shows no error
- **GIVEN** an earlier sign-in failed and its message is showing
- **WHEN** the user closes the sign-in sheet
- **THEN** no error is shown and Sign in can be tapped again

#### Scenario: Offline sign-in says offline
- **WHEN** sign-in fails because the device is offline
- **THEN** the screen says the user is offline and to check their connection

#### Scenario: Unavailable sign-in service says try later
- **WHEN** sign-in fails because Keycloak is unreachable, times out, or answers with a server error or 429
- **THEN** the screen says the sign-in service isn't available and to try again in a moment

#### Scenario: Other sign-in failure shows a generic failure
- **WHEN** sign-in fails for any other reason, or there is no window to present it from
- **THEN** the screen says sign-in failed and to try again

#### Scenario: Every sign-in asks for credentials
- **WHEN** the user taps Sign in soon after an earlier Keycloak sign-in on the same iPhone
- **THEN** Keycloak asks for credentials instead of reusing the earlier browser session

#### Scenario: Ended sign-in is explained
- **WHEN** the sign-in screen shows because Keycloak rejected a renewal
- **THEN** it says the sign-in has ended and the messages are still on the iPhone

#### Scenario: Refused account is explained
- **WHEN** an account that does not own the device's data signs in
- **THEN** key setup does not start and the screen says the iPhone has another account's messages
