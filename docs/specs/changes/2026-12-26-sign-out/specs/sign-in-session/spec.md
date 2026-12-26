## ADDED Requirements
### Requirement: Sign-out
The app SHALL let the signed-in user sign out from the conversation list's settings menu, after confirming. Signing out SHALL delete everything the app keeps on the iPhone (messages, keys, contacts' keys, owner and saved sign-in), SHALL work without the network, and SHALL end only this sign-in in Keycloak. The app SHALL NOT show the user as signed out while the data can still be read.

#### Scenario: Sign Out is the last menu option
- **WHEN** the user opens the settings menu at the top right of the conversation list
- **THEN** its last option is Sign Out, in red

#### Scenario: Sign-out asks first
- **WHEN** the user taps Sign Out
- **THEN** an alert says that the messages on this iPhone will be deleted and can't be recovered
- **AND** cancelling it changes nothing

#### Scenario: Confirmed sign-out deletes everything
- **WHEN** the user confirms
- **THEN** the sign-in screen shows
- **AND** the database, its key and the saved sign-in are gone, and relaunching asks to sign in

#### Scenario: Only this sign-in ends
- **WHEN** the user signs out
- **THEN** Keycloak is asked to end this one sign-in, and the account's other devices stay signed in

#### Scenario: Offline sign-out still deletes everything
- **WHEN** the user signs out and Keycloak cannot be reached
- **THEN** everything on the iPhone is deleted and the sign-in screen shows

#### Scenario: Renewal in progress is not saved
- **GIVEN** the sign-in is being renewed
- **WHEN** the user signs out
- **THEN** the renewed sign-in is not saved, and it is the one Keycloak is asked to end

#### Scenario: Late work cannot reach the next account
- **GIVEN** a message or backlog sync is still being handled
- **WHEN** the user signs out
- **THEN** nothing it writes is stored

#### Scenario: Failed deletion keeps the user signed in
- **WHEN** the database key cannot be deleted
- **THEN** an alert says that sign-out failed, and the messages and the sign-in are kept

#### Scenario: Interrupted sign-out finishes at the next launch
- **GIVEN** the app was closed after the database key was deleted
- **WHEN** it launches
- **THEN** the remaining data is deleted and the sign-in screen shows

#### Scenario: Unreadable database key deletes nothing
- **WHEN** the app launches and the Keychain cannot say whether the database key exists
- **THEN** the database is kept and the storage error screen shows

#### Scenario: Another account can sign in after sign-out
- **WHEN** a different account signs in after a sign-out
- **THEN** it becomes the owner, gets new keys and sees none of the earlier conversations

#### Scenario: Same account starts afresh
- **WHEN** the same account signs in after a sign-out
- **THEN** it gets new keys and its conversation list starts empty

## MODIFIED Requirements
### Requirement: Ended sign-in
Unless the user signs out, the app SHALL end the sign-in only when Keycloak rejects its renewal. It SHALL then delete the saved sign-in and show the sign-in screen saying the sign-in has ended, and SHALL keep the device's messages and keys. It SHALL stay signed in when the network or Keycloak is unavailable.

#### Scenario: Rejected renewal ends the sign-in
- **WHEN** Keycloak rejects the renewal
- **THEN** the saved sign-in is deleted and the sign-in screen says the sign-in has ended

#### Scenario: Messages and keys survive
- **WHEN** a sign-in ends and the same account signs in again
- **THEN** its conversations are there and no new keys are generated

#### Scenario: Open chat survives signing in again
- **GIVEN** a chat with an unsent draft was open when the sign-in ended
- **WHEN** the same account signs in without closing the app
- **THEN** the same chat and draft are there

#### Scenario: Signing in again catches up
- **GIVEN** the sign-in ended with the conversations or a chat open
- **WHEN** the same account signs in without closing the app
- **THEN** missed messages are fetched, an open chat connects again, and errors from the ended sign-in are gone

#### Scenario: Offline renewal stays signed in
- **WHEN** a renewal fails because the device is offline
- **THEN** the request fails, the user stays signed in and the next request tries again

#### Scenario: Keycloak outage stays signed in
- **WHEN** a renewal fails because Keycloak is unreachable, times out, or answers 429 or a server error
- **THEN** the request fails, the user stays signed in and the next request tries again

