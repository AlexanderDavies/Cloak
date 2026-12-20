# onboarding Specification

- **Last changed by:** changes/archive/2026-06-20-slice-1-onboarding-keys

## Purpose
A new user's first steps: the branded Keycloak sign-in and registration, the key setup screen that registers the device before the conversation list, and the error screen shown when the app cannot start.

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

### Requirement: Launch error screen
When the app cannot start, because its build configuration is missing or invalid or its local encrypted database cannot be opened, it SHALL show a fixed error screen that names which of the two failed and what to do, and SHALL NOT show the underlying error.

#### Scenario: Missing configuration shows the configuration error
- **WHEN** a build configuration value is missing or invalid at launch
- **THEN** the launch error screen says the build is not configured, without opening the local database

#### Scenario: Unopenable database shows the storage error
- **WHEN** the configuration is valid but the local encrypted database cannot be opened at launch
- **THEN** the launch error screen says local storage is unavailable and to restart the app
