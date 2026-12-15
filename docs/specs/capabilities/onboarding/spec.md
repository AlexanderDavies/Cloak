# onboarding Specification

- **Last changed by:** changes/archive/2026-06-20-slice-1-onboarding-keys

## Purpose
A new user's first steps: the branded Keycloak sign-in and registration, and the key setup screen that registers the device before the conversation list.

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
After sign-in the app SHALL show key setup until the device is registered, and SHALL offer a retry when registration fails.

#### Scenario: Setup reaches ready
- **WHEN** registration succeeds
- **THEN** the setup screen reaches ready

#### Scenario: Failed setup shows failed
- **WHEN** publishing the keys fails
- **THEN** the setup screen shows failed

#### Scenario: Retry after failure reaches ready
- **WHEN** the user retries after a failure and registration succeeds
- **THEN** the setup screen reaches ready
