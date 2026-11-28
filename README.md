# GracePoint Church - Student Handoff

This is the complete source project for the church login assignment. It includes
username/email identification, password and email-code verification, three access
roles, and Admin-only account creation, soft deletion, and restoration.

## Use the hosted version

Open https://gracepoint.freehosting.dev/index.php.
No local installation is required. The hosting and Resend accounts already belong
to the student; new accounts are not needed.

## Run locally on Windows without XAMPP

### 1. Install PHP

Download a supported PHP 8.4 x64 Windows ZIP from https://www.php.net/downloads.php
and extract it, for example to `C:\php`. Install the matching Microsoft Visual C++
runtime if PHP reports that a required runtime DLL is missing.

Copy `php.ini-development` to `php.ini` inside the PHP installation. Set
`extension_dir` to the absolute path of its extension directory and enable these
extensions (remove their leading semicolons if present):

```ini
extension_dir = "C:\php\ext"
extension = pdo_sqlite
extension = curl
date.timezone = UTC
session.use_strict_mode = 1
session.cookie_httponly = 1
session.cookie_samesite = Lax
```

Check the runtime and extensions:

```powershell
& 'C:\php\php.exe' -v
& 'C:\php\php.exe' -m
```

The extension list must include `PDO`, `pdo_sqlite`, and `curl`. Adjust the
example paths if PHP is installed somewhere else.

### 2. Extract this project

Extract it to a writable folder, for example:

```text
C:\Projects\church_login_system
```

Ensure `index.php` is directly inside that folder. The included
[config.php](config.php) is already configured for SQLite. Do not change it to the
hosted MySQL settings. Apache, MySQL, Composer, and XAMPP are not required.

### 3. Configure email delivery

The real API key is intentionally not included in this handoff. Use the student's
existing Resend account; do not create a new account unnecessarily.

Copy [secrets.example.php](secrets.example.php) to `secrets.php` in the same
directory. In the copy:

1. Replace `REPLACE_WITH_YOUR_RESEND_API_KEY` with the existing real Resend key.
2. Keep `resend_from` set to `onboarding@resend.dev` for this test.
3. Set `resend_test_recipient` to `charlesanani837@gmail.com`.
4. Preserve the PHP direct-access guard at the top.

Alternatively, privately download the working hosted `secrets.php` into this
local project. Do not publish or share its contents or add it to source control.
Do not edit the example template to contain a real key.

The test recipient sends codes for all accounts to the same mailbox without
changing account emails. The verification page displays an assignment-test warning.
This does not verify individual users' email ownership and must not be used for
real-user deployment. Resend's test sender restricts recipients to its account
owner's email.

For normal delivery later, remove the test-recipient entry or set it to `''`,
configure a verified sender domain in Resend, and give each account its own
real registered email.

Internet access is required for email codes. Without working email settings,
the application opens but login cannot be completed. Codes are never shown on screen.

### 4. Start the server

Open PowerShell and run:

```powershell
& 'C:\php\php.exe' -S 127.0.0.1:8000 -t 'C:\Projects\church_login_system'
```

Replace the executable and project paths with their actual locations. Keep this
window open while using the application. Press `Ctrl+C` to stop the server;
use the same command to start it again after closing it or rebooting.

Visit http://127.0.0.1:8000/index.php.

### 5. Sign in

| Role | Username | Password |
|---|---|---|
| Admin | `admin` | `Admin123!` |
| Pastor | `pastor` | `Pastor123!` |
| Church Secretary | `secretary` | `Secretary123!` |

Passwords are case-sensitive and include `!`. Sign in using the username and
password, then enter the emailed six-digit code for that account. Email subjects
identify the username.

No local database is included. On the first sign-in attempt, the application
creates `church_auth.sqlite` and the three demo accounts automatically. Do not
run [setup.php](setup.php) or import [schema.sql](schema.sql) for local SQLite;
those files are MySQL alternatives only.

The local SQLite database and hosted MySQL database are separate. Account changes
on one installation do not affect the other.

## Verify the assignment

- Admin can access leadership content and User management.
- Pastor can access leadership content but cannot open User management.
- Church Secretary cannot access leadership content or User management.
- Directly visiting `/users.php` as either non-admin role returns access denied.
- Admin can create users, delete them without removing the database row, and restore them.
- Deleted accounts cannot sign in or use an existing session on its next protected request.
- Admin cannot delete their own signed-in account.

## Code limits and troubleshooting

- Codes expire after five minutes; five incorrect attempts end pending verification.
- Wait 60 seconds between sends. Each account has at most five send attempts per
  15-minute window, including failed sends. Resending replaces that session's old
  code without resetting its verification-attempt count.
- Missing email settings: confirm the file is named `secrets.php`, not just
  `secrets.example.php`, and contains the real key.
- Delivery failure: check cURL, internet access, API-key permissions, and Resend's
  email dashboard. Do not disable TLS certificate verification.
- No email: check spam and the configured test mailbox. A provider-accepted request
  does not guarantee delivery.
- Port 8000 already used: choose `127.0.0.1:8001` in the start command and browser URL.
- "Could not find driver": enable `pdo_sqlite` in the PHP configuration actually
  loaded by `php.exe`; use `php.exe --ini` to locate it.

## Automated tests

From the project directory:

```powershell
& .\tests\soft-delete.ps1 -PhpPath 'C:\php\php.exe'
```

Tests use temporary databases and a local fake email provider. They do not send real
emails or alter the application database. They cover email verification, shared
test delivery, role permissions, account creation, soft deletion, and restoration.

## Protect secrets

The included [.gitignore](.gitignore) excludes real secrets and SQLite databases.
The included [.htaccess](.htaccess) blocks direct Apache access to secret files.
PHP's built-in server ignores `.htaccess`, so keep the template's PHP access guard.
On hosted deployments, merge protection with existing host rules and verify that
direct requests for `secrets.php` return HTTP 403.

Use fictional assignment data only. Change known demo passwords before broader use.
The local PHP development server is not a production hosting server.
