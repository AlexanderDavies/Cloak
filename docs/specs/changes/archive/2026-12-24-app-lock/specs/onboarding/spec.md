## MODIFIED Requirements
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
