## MODIFIED Requirements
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
