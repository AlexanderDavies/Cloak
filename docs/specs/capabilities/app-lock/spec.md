# app-lock Specification

- **Last changed by:** changes/archive/2026-12-24-app-lock

## Purpose
Keeping someone who holds the user's unlocked iPhone out of Cloak: when the app locks, how it is unlocked with Face ID, Touch ID or the iPhone's passcode, and what is hidden meanwhile. It covers the screen; encryption at rest belongs to `device-keys` and the saved sign-in to `sign-in-session`.

## Requirements
### Requirement: Locking
On an iPhone with a passcode the app SHALL be locked when it launches with a saved sign-in, and when it returns after 60 seconds or more in the background while someone is signed in, whether or not that sign-in could be saved. Time away SHALL be measured by a clock the user cannot change. It SHALL NOT lock after a shorter absence or straight after a Keycloak sign-in.

#### Scenario: Launch with a saved sign-in is locked
- **WHEN** the app launches with a saved sign-in
- **THEN** the lock screen shows and no conversation is visible

#### Scenario: Long absence locks
- **WHEN** the app returns after 60 seconds or more in the background
- **THEN** the lock screen shows

#### Scenario: Unsaved sign-in still locks
- **GIVEN** the user is signed in but saving the sign-in failed
- **WHEN** the app returns after 60 seconds or more in the background
- **THEN** the lock screen shows

#### Scenario: Short absence does not lock
- **WHEN** the app returns after less than 60 seconds in the background
- **THEN** the user carries on without unlocking

#### Scenario: Changing the phone's clock does not skip the lock
- **WHEN** the phone's date is moved back while the app is away for 60 seconds or more
- **THEN** the lock screen shows on return

#### Scenario: Fresh sign-in is not locked
- **WHEN** the user has just signed in through Keycloak
- **THEN** the app goes on without asking to unlock

### Requirement: Unlocking
The app SHALL unlock only when iOS confirms the iPhone's owner by Face ID, Touch ID or passcode. It SHALL prompt once by itself each time it locks, and again only when the user taps Unlock.

#### Scenario: Confirmed owner unlocks
- **WHEN** iOS confirms the owner
- **THEN** the app unlocks

#### Scenario: Failed or cancelled prompt stays locked
- **WHEN** the prompt fails or is cancelled
- **THEN** the app stays locked and offers Unlock without prompting again by itself

#### Scenario: Unlocking returns to the same place
- **GIVEN** a chat with an unsent draft was open when the app locked
- **WHEN** the user unlocks
- **THEN** the same chat and draft are there

### Requirement: Hidden content
The app SHALL cover all its content, including sheets and the keyboard, whenever it is not active or is locked, and SHALL hide covered content from touch and VoiceOver.

#### Scenario: Leaving the app covers it at once
- **WHEN** the app stops being active
- **THEN** its content is covered before iOS takes the app switcher picture

#### Scenario: Locked content cannot be reached
- **WHEN** the app is locked
- **THEN** the content behind the lock screen cannot be tapped or read by VoiceOver

### Requirement: iPhone without a passcode
When the iPhone has no passcode the app SHALL NOT lock and SHALL NOT keep a saved sign-in, so each launch asks for a Keycloak sign-in.

#### Scenario: Sign-in is not saved without a passcode
- **WHEN** the user signs in on an iPhone with no passcode
- **THEN** the app works but the sign-in is not saved

#### Scenario: Passcode removed before a launch
- **WHEN** the app launches with a saved sign-in and the iPhone no longer has a passcode
- **THEN** the saved sign-in is deleted and the sign-in screen shows

#### Scenario: Passcode removed while running
- **WHEN** the lock is due in a running app and the iPhone no longer has a passcode
- **THEN** the app carries on unlocked and the saved sign-in is deleted
