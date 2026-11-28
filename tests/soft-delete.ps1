param(
    [string]$PhpPath = "$env:LOCALAPPDATA\Programs\ChurchPortalPHP\php.exe"
)

$ErrorActionPreference = 'Stop'
$project = Split-Path $PSScriptRoot -Parent
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('church-soft-delete-' + [guid]::NewGuid().ToString('N'))
$server = $null
$mailServer = $null

function Assert-True($Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Get-Page($Session, [string]$Path) {
    Invoke-WebRequest -UseBasicParsing "$base/$Path" -WebSession $Session
}

function Get-Token($Page) {
    $token = [regex]::Match($Page.Content, 'name="csrf_token" value="([^"]+)"').Groups[1].Value
    Assert-True ($token.Length -gt 0) 'Missing CSRF token.'
    return $token
}

function Post-Page($Session, [hashtable]$Body, [string]$Path = 'users.php') {
    Invoke-WebRequest -UseBasicParsing "$base/$Path" -WebSession $Session -Method Post -Body $Body
}

function Assert-Status($Session, [string]$Path, [int]$Expected, [hashtable]$Body) {
    try {
        if ($null -eq $Body) {
            $response = Get-Page $Session $Path
        } else {
            $response = Post-Page $Session $Body $Path
        }
        $actual = [int]$response.StatusCode
    } catch [System.Net.WebException] {
        if ($null -eq $_.Exception.Response) { throw }
        $actual = [int]$_.Exception.Response.StatusCode
    }
    Assert-True ($actual -eq $Expected) "Expected HTTP $Expected for $Path; got $actual."
}

function Sign-In([string]$Username, [string]$Password) {
    $session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $page = Get-Page $session 'index.php'
    $verify = Post-Page $session @{csrf_token=(Get-Token $page);identity=$Username;password=$Password} 'index.php'
    $code = Get-MailCode
    Assert-True ($code.Length -eq 6) "Password login failed for $Username."
    $dashboard = Post-Page $session @{csrf_token=(Get-Token $verify);code=$code} 'verify.php'
    Assert-True ($dashboard.Content -match 'Verification complete') "Verification failed for $Username."
    return $session
}

function Get-MailCode {
    $mail = Get-Content -LiteralPath (Join-Path $testRoot 'outbox.jsonl') -Tail 1 | ConvertFrom-Json
    return [regex]::Match($mail.text, 'Your verification code is: ([0-9]{6})').Groups[1].Value
}

function Run-TestSql([string]$Sql) {
    & $PhpPath -r '$pdo = new PDO(''sqlite:'' . $argv[1]); $pdo->exec($argv[2]);' (Join-Path $testRoot 'church_auth.sqlite') $Sql
    Assert-True ($LASTEXITCODE -eq 0) 'Test database update failed.'
}

function Update-Pending($Session, [string]$Field, [int]$Value) {
    $id = $Session.Cookies.GetCookies([uri]$base)['PHPSESSID'].Value
    & $PhpPath -d "session.save_path=$testRoot" -r 'session_id($argv[1]); session_start(); $_SESSION[''pending_2fa''][$argv[2]] = (int)$argv[3]; session_write_close();' $id $Field $Value
    Assert-True ($LASTEXITCODE -eq 0) 'Test session update failed.'
}

function Get-Pending($Session) {
    $id = $Session.Cookies.GetCookies([uri]$base)['PHPSESSID'].Value
    $json = & $PhpPath -d "session.save_path=$testRoot" -r 'session_id($argv[1]); session_start(); echo json_encode($_SESSION[''pending_2fa''] ?? null);' $id
    Assert-True ($LASTEXITCODE -eq 0) 'Test session inspection failed.'
    return ($json | ConvertFrom-Json)
}

function Get-Accounts {
    $json = & $PhpPath -r '$pdo = new PDO(''sqlite:'' . $argv[1]); echo json_encode($pdo->query(''SELECT id, username, email, password_hash, role, is_active FROM users ORDER BY id'')->fetchAll(PDO::FETCH_ASSOC));' (Join-Path $testRoot 'church_auth.sqlite')
    Assert-True ($LASTEXITCODE -eq 0) 'Could not inspect the test database.'
    return ($json | ConvertFrom-Json)
}

try {
    Assert-True (Test-Path -LiteralPath $PhpPath) 'PHP executable not found.'
    New-Item -ItemType Directory -Path $testRoot | Out-Null
    @('config.php', 'email.php', 'index.php', 'verify.php', 'dashboard.php', 'users.php', 'logout.php', 'forbidden.php') |
        ForEach-Object { Copy-Item -LiteralPath (Join-Path $project $_) -Destination $testRoot }
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'resend-mock.php') -Destination $testRoot
    Set-Content -LiteralPath (Join-Path $testRoot 'secrets.php') -Value "<?php return ['resend_api_key' => 'test-only-key'];" -Encoding ASCII
    $config = Get-Content -LiteralPath (Join-Path $testRoot 'config.php') -Raw
    Assert-True ($config -match "const DB_DRIVER = 'sqlite';") 'Tests require DB_DRIVER set to sqlite to avoid accessing a real MySQL database.'
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    $listener.Stop()
    $listener.Start()
    $mailPort = $listener.LocalEndpoint.Port
    $listener.Stop()
    if ($mailPort -eq $port) { throw 'Test ports collided. Run the tests again.' }
    $emailPath = Join-Path $testRoot 'email.php'
    $emailSource = Get-Content -LiteralPath $emailPath -Raw -Encoding UTF8
    Assert-True ($emailSource.Contains('https://api.resend.com/emails')) 'Resend endpoint not found in the test copy.'
    [IO.File]::WriteAllText($emailPath, $emailSource.Replace('https://api.resend.com/emails', "http://127.0.0.1:$mailPort"), (New-Object Text.UTF8Encoding $false))
    $mailServer = Start-Process -FilePath $PhpPath -ArgumentList @('-S', "127.0.0.1:$mailPort", '-t', "`"$testRoot`"", "`"$(Join-Path $testRoot 'resend-mock.php')`"") -PassThru -WindowStyle Hidden -RedirectStandardOutput (Join-Path $testRoot 'mail.out') -RedirectStandardError (Join-Path $testRoot 'mail.err')
    $base = "http://127.0.0.1:$port"
    $server = Start-Process -FilePath $PhpPath -ArgumentList @('-d', "session.save_path=`"$testRoot`"", '-S', "127.0.0.1:$port", '-t', "`"$testRoot`"") -PassThru -WindowStyle Hidden -RedirectStandardOutput (Join-Path $testRoot 'server.out') -RedirectStandardError (Join-Path $testRoot 'server.err')
    $ready = $false
    for ($i = 0; $i -lt 30; $i++) {
        if ($server.HasExited) { throw 'Test server exited before becoming ready.' }
        $client = New-Object Net.Sockets.TcpClient
        try {
            $client.Connect('127.0.0.1', $port)
            $ready = $true
        } catch [Net.Sockets.SocketException] {
            Start-Sleep -Milliseconds 100
        } finally {
            $client.Dispose()
        }
        if ($ready) { break }
    }
    Assert-True $ready 'Test server did not start.'

    $bootstrap = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $page = Get-Page $bootstrap 'index.php'
    $page = Post-Page $bootstrap @{csrf_token=(Get-Token $page);identity='admin';password='incorrect'} 'index.php'
    Run-TestSql "UPDATE users SET email = username || '@example.com';"
    $admin = Sign-In 'admin' 'Admin123!'
    $pastor = Sign-In 'pastor' 'Pastor123!'
    $page = Get-Page $admin 'users.php'
    $token = Get-Token $page
    $original = @(Get-Accounts)
    $adminId = ($original | Where-Object username -eq 'admin').id
    $pastorAccount = $original | Where-Object username -eq 'pastor'
    $pastorId = $pastorAccount.id

    Assert-Status $pastor 'users.php' 403 $null
    Assert-Status $pastor 'users.php' 403 @{csrf_token=$token;action='delete';user_id=$adminId}
    Assert-Status $pastor 'users.php' 403 @{csrf_token=$token;action='restore';user_id=$adminId}
    Assert-Status $admin 'users.php' 419 @{csrf_token='invalid';action='delete';user_id=$pastorId}

    $page = Post-Page $admin @{csrf_token=$token;action='delete';user_id=$adminId}
    Assert-True ($page.Content -match 'cannot delete your own account') 'Self-deletion was not rejected.'
    foreach ($id in @('invalid', '0', '-1', '999999')) {
        $page = Post-Page $admin @{csrf_token=$token;action='delete';user_id=$id}
        Assert-True ($page.Content -match 'Select a valid user account|account was not found') "Invalid user ID $id was not rejected."
    }

    $pending = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    Run-TestSql "UPDATE email_verification_limits SET last_attempt_at = 0 WHERE user_id = $pastorId;"
    $page = Get-Page $pending 'index.php'
    $verification = Post-Page $pending @{csrf_token=(Get-Token $page);identity='pastor';password='Pastor123!'} 'index.php'
    $code = Get-MailCode
    Assert-True ($code.Length -eq 6) 'Pending verification setup failed.'

    $page = Post-Page $admin @{csrf_token=$token;action='delete';user_id=$pastorId}
    Assert-True ($page.Content -match 'User deleted') 'Deletion did not succeed.'
    $accounts = @(Get-Accounts)
    $deleted = $accounts | Where-Object id -eq $pastorId
    Assert-True ($accounts.Count -eq $original.Count -and $deleted.is_active -eq 0) 'Soft deletion removed a row or did not mark it inactive.'
    Assert-True ($deleted.password_hash -eq $pastorAccount.password_hash -and $deleted.role -eq $pastorAccount.role -and $deleted.email -eq $pastorAccount.email) 'Soft deletion changed account data.'
    Assert-True ($page.Content -match '(?s)id="deleted-users".*Restore pastor') 'Deleted account is missing its restore action.'

    $page = Post-Page $admin @{csrf_token=$token;action='delete';user_id=$pastorId}
    Assert-True ($page.Content -match 'status has already changed') 'Repeated deletion was not rejected.'
    $blocked = Get-Page $pastor 'dashboard.php'
    Assert-True ($blocked.Content -match 'account is no longer active') 'Existing session was not blocked.'
    $page = Post-Page $pending @{csrf_token=(Get-Token $verification);code=$code} 'verify.php'
    Assert-True ($page.Content -match 'Welcome back') 'Deleted account completed pending verification.'
    $anonymous = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $page = Get-Page $anonymous 'index.php'
    $page = Post-Page $anonymous @{csrf_token=(Get-Token $page);identity='pastor';password='Pastor123!'} 'index.php'
    Assert-True ($page.Content -match 'login details do not match') 'Deleted account could sign in.'

    $page = Post-Page $admin @{csrf_token=$token;action='restore';user_id=$pastorId}
    Assert-True ($page.Content -match 'User restored') 'Restoration did not succeed.'
    $accounts = @(Get-Accounts)
    $restored = $accounts | Where-Object id -eq $pastorId
    Assert-True ($accounts.Count -eq $original.Count -and $restored.is_active -eq 1 -and $restored.password_hash -eq $pastorAccount.password_hash) 'Restoration did not preserve the account.'
    $page = Post-Page $admin @{csrf_token=$token;action='restore';user_id=$pastorId}
    Assert-True ($page.Content -match 'status has already changed') 'Repeated restoration was not rejected.'
    Run-TestSql "UPDATE email_verification_limits SET last_attempt_at = 0 WHERE user_id = $pastorId;"
    $pastor = Sign-In 'pastor' 'Pastor123!'
    Assert-Status $pastor 'users.php' 403 $null

    $page = Post-Page $admin @{csrf_token=$token;action='create';full_name='Test User';username='test.user';email='test@example.test';password='TestPassword123!';role='Church Secretary'}
    Assert-True ($page.Content -match 'account created successfully') 'Account creation regressed.'
    Write-Output 'PASS: soft delete, row preservation, restore, original credentials, session revocation, pending verification, self-delete prevention, admin authorization, CSRF, invalid/stale actions, and account creation.'

    # Exercise email delivery without real credentials or external requests.
    $testUser = (@(Get-Accounts) | Where-Object username -eq 'test.user')
    $testId = $testUser.id
    Run-TestSql "UPDATE users SET email = 'test@example.com' WHERE id = $testId;"
    $emailSession = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $page = Get-Page $emailSession 'index.php'
    $beforeMail = @(Get-Content -LiteralPath (Join-Path $testRoot 'outbox.jsonl')).Count
    $page = Post-Page $emailSession @{csrf_token=(Get-Token $page);identity='test@example.com';password='wrong'} 'index.php'
    Assert-True ($page.Content -match 'login details do not match') 'Invalid password was accepted.'
    Assert-True (@(Get-Content -LiteralPath (Join-Path $testRoot 'outbox.jsonl')).Count -eq $beforeMail) 'Invalid password caused an email.'
    $page = Post-Page $emailSession @{csrf_token=(Get-Token $page);identity='test@example.com';password='TestPassword123!'} 'index.php'
    $emailToken = Get-Token $page
    $firstCode = Get-MailCode
    $challenge = Get-Pending $emailSession
    Assert-True ($challenge.otp_hash -ne $firstCode -and ($challenge.expires - $challenge.sent_at) -eq 300) 'Challenge was not hashed or its expiry is not five minutes.'
    Assert-True ($page.Content -notmatch 'DEVELOPMENT DEMO CODE' -and $page.Content -notmatch $firstCode) 'Code leaked into verification HTML.'
    $mail = Get-Content -LiteralPath (Join-Path $testRoot 'outbox.jsonl') -Tail 1 | ConvertFrom-Json
    Assert-True ($mail.to[0] -eq 'test@example.com') 'Code was not sent to the registered email.'
    Assert-Status $emailSession 'verify.php' 419 @{csrf_token='invalid';action='resend'}
    $page = Post-Page $emailSession @{csrf_token=$emailToken;action='resend'} 'verify.php'
    Assert-True ($page.Content -match 'wait at least 60 seconds') 'Immediate resend was not blocked.'
    Assert-True (@(Get-Content -LiteralPath (Join-Path $testRoot 'outbox.jsonl')).Count -eq ($beforeMail + 1)) 'Cooldown allowed another email.'
    $parallel = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $page = Get-Page $parallel 'index.php'
    $page = Post-Page $parallel @{csrf_token=(Get-Token $page);identity='test.user';password='TestPassword123!'} 'index.php'
    Assert-True ($page.Content -match 'wait at least 60 seconds') 'New session bypassed account cooldown.'

    Run-TestSql "UPDATE email_verification_limits SET last_attempt_at = 0 WHERE user_id = $testId;"
    $page = Post-Page $emailSession @{csrf_token=$emailToken;action='verify';code='bad123'} 'verify.php'
    Assert-True ($page.Content -match 'not correct') 'Malformed code was accepted.'
    $page = Post-Page $emailSession @{csrf_token=$emailToken;action='resend'} 'verify.php'
    $newCode = Get-MailCode
    Assert-True ($page.Content -match 'A new code has been requested') 'Resend failed.'
    Assert-True ((Get-Pending $emailSession).tries -eq 1) 'Resend reset the verification-attempt count.'
    if ($firstCode -ne $newCode) {
        $page = Post-Page $emailSession @{csrf_token=$emailToken;code=$firstCode} 'verify.php'
        Assert-True ($page.Content -match 'not correct') 'Previous code was accepted after resend.'
    }
    $page = Post-Page $emailSession @{csrf_token=$emailToken;code=$newCode} 'verify.php'
    Assert-True ($page.Content -match 'Verification complete') 'New code was not accepted.'
    $page = Get-Page $emailSession 'logout.php'
    $page = Post-Page $emailSession @{csrf_token=$emailToken;code=$newCode} 'verify.php'
    Assert-True ($page.Content -match 'Welcome back') 'Code replay was accepted after sign-out.'

    Run-TestSql "UPDATE email_verification_limits SET last_attempt_at = 0 WHERE user_id = $testId;"
    $page = Get-Page $parallel 'index.php'
    $page = Post-Page $parallel @{csrf_token=(Get-Token $page);identity='test.user';password='TestPassword123!'} 'index.php'
    $parallelToken = Get-Token $page
    Update-Pending $parallel 'expires' 1
    $page = Post-Page $parallel @{csrf_token=$parallelToken;code=(Get-MailCode)} 'verify.php'
    Assert-True ($page.Content -match 'code expired') 'Expired code was accepted.'

    Run-TestSql "UPDATE email_verification_limits SET last_attempt_at = 0 WHERE user_id = $testId;"
    $page = Post-Page $parallel @{csrf_token=(Get-Token $page);identity='test.user';password='TestPassword123!'} 'index.php'
    $parallelToken = Get-Token $page
    for ($i = 0; $i -lt 5; $i++) {
        $page = Post-Page $parallel @{csrf_token=$parallelToken;code='000000'} 'verify.php'
    }
    Assert-True ($page.Content -match 'Too many incorrect codes') 'Five incorrect codes did not end verification.'
    Run-TestSql "UPDATE email_verification_limits SET last_attempt_at = 0, send_count = 5 WHERE user_id = $testId;"
    $page = Post-Page $parallel @{csrf_token=(Get-Token $page);identity='test.user';password='TestPassword123!'} 'index.php'
    Assert-True ($page.Content -match 'at most 5 codes per account') 'Per-account send limit was bypassed.'

    Run-TestSql "UPDATE email_verification_limits SET last_attempt_at = 0, window_started_at = 0 WHERE user_id = $testId;"
    Set-Content -LiteralPath (Join-Path $testRoot 'fail-mail') -Value 'fail'
    $page = Post-Page $parallel @{csrf_token=(Get-Token $page);identity='test.user';password='TestPassword123!'} 'index.php'
    Assert-True ($page.Content -match 'Unable to send the verification email') 'Provider rejection was not surfaced.'
    $page = Get-Page $parallel 'verify.php'
    Assert-True ($page.Content -match 'Welcome back') 'Provider failure left a usable verification challenge.'
    Remove-Item -LiteralPath (Join-Path $testRoot 'fail-mail')
    Run-TestSql "UPDATE email_verification_limits SET last_attempt_at = 0 WHERE user_id = $testId;"
    Set-Content -LiteralPath (Join-Path $testRoot 'malformed-mail') -Value 'malformed'
    $page = Post-Page $parallel @{csrf_token=(Get-Token $page);identity='test.user';password='TestPassword123!'} 'index.php'
    Assert-True ($page.Content -match 'Unable to send the verification email') 'Invalid provider response was accepted.'
    Remove-Item -LiteralPath (Join-Path $testRoot 'malformed-mail')
    Remove-Item -LiteralPath (Join-Path $testRoot 'secrets.php')
    Run-TestSql "UPDATE email_verification_limits SET last_attempt_at = 0 WHERE user_id = $testId;"
    $page = Post-Page $parallel @{csrf_token=(Get-Token $page);identity='test.user';password='TestPassword123!'} 'index.php'
    Assert-True ($page.Content -match 'Verification email is not configured') 'Missing secret did not fail explicitly.'
    Assert-True ($page.Content -notmatch 'test-only-key|Your verification code is:') 'Failure leaked secret data.'
    Set-Content -LiteralPath (Join-Path $testRoot 'secrets.php') -Value "<?php return ['resend_api_key' => 'test-only-key'];" -Encoding ASCII
    Run-TestSql "UPDATE email_verification_limits SET last_attempt_at = 0, window_started_at = 0 WHERE user_id = $testId;"
    $page = Post-Page $parallel @{csrf_token=(Get-Token $page);identity='test.user';password='TestPassword123!'} 'index.php'
    $changedEmailCode = Get-MailCode
    $parallelToken = Get-Token $page
    Run-TestSql "UPDATE users SET email = 'changed@example.com' WHERE id = $testId;"
    $page = Post-Page $parallel @{csrf_token=$parallelToken;code=$changedEmailCode} 'verify.php'
    Assert-True ($page.Content -match 'email has changed') 'A code sent to an outdated address was accepted.'
    $logs = Get-Content -LiteralPath (Join-Path $testRoot 'server.err') -Raw
    Assert-True ($logs -notmatch 'test-only-key|Your verification code is:') 'Application logs leaked secret data.'
    Write-Output 'PASS: registered email delivery, no on-screen codes, invalid password, resend, CSRF, cross-session cooldown, code replacement, replay, expiry, five attempts, send limit, provider rejection, malformed response, and missing secrets.'
    Set-Content -LiteralPath (Join-Path $testRoot 'secrets.php') -Value "<?php return ['resend_api_key' => 'test-only-key', 'resend_test_recipient' => 'charlesanani837@gmail.com'];" -Encoding ASCII
    Run-TestSql "UPDATE users SET email = username || '@gracepoint.test'; UPDATE email_verification_limits SET last_attempt_at = 0, window_started_at = 0;"
    $beforeShared = @(Get-Accounts) | ConvertTo-Json -Compress
    foreach ($account in @(
        @{username='admin';password='Admin123!';role='Admin'},
        @{username='pastor';password='Pastor123!';role='Pastor'},
        @{username='secretary';password='Secretary123!';role='Church Secretary'}
    )) {
        $sharedSession = New-Object Microsoft.PowerShell.Commands.WebRequestSession
        $page = Get-Page $sharedSession 'index.php'
        $page = Post-Page $sharedSession @{csrf_token=(Get-Token $page);identity=$account.username;password=$account.password} 'index.php'
        Assert-True ($page.Content -match 'Assignment test mode' -and $page.Content -match '@gmail.com') 'Shared delivery warning or destination missing.'
        $sharedToken = Get-Token $page
        $sharedCode = Get-MailCode
        $mail = Get-Content -LiteralPath (Join-Path $testRoot 'outbox.jsonl') -Tail 1 | ConvertFrom-Json
        Assert-True ($mail.to[0] -eq 'charlesanani837@gmail.com' -and $mail.subject.EndsWith($account.username)) 'Shared delivery target or account identification is wrong.'
        $pendingShared = Get-Pending $sharedSession
        Assert-True ($pendingShared.email -eq ($account.username + '@gracepoint.test') -and $pendingShared.delivery_email -eq 'charlesanani837@gmail.com' -and $pendingShared.test_delivery) 'Shared delivery altered account binding.'
        $page = Post-Page $sharedSession @{csrf_token=$sharedToken;code=$sharedCode} 'verify.php'
        Assert-True ($page.Content -match 'Verification complete' -and $page.Content.Contains($account.role + ' access')) 'Shared delivery sign-in used the wrong role.'
        if ($account.username -eq 'admin') {
            Assert-Status $sharedSession 'users.php' 200 $null
        } else {
            Assert-Status $sharedSession 'users.php' 403 $null
        }
        if ($account.username -eq 'secretary') {
            Assert-True ($page.Content -notmatch 'id="leadership"') 'Secretary received leadership content.'
        } else {
            Assert-True ($page.Content -match 'id="leadership"') 'Leadership role lost leadership content.'
        }
    }
    Assert-True (((@(Get-Accounts) | ConvertTo-Json -Compress)) -ceq $beforeShared) 'Shared delivery changed account records.'
    Run-TestSql "UPDATE email_verification_limits SET last_attempt_at = 0, window_started_at = 0 WHERE user_id = $testId;"
    Set-Content -LiteralPath (Join-Path $testRoot 'secrets.php') -Value "<?php return ['resend_api_key' => 'test-only-key', 'resend_test_recipient' => 'invalid-address'];" -Encoding ASCII
    $page = Get-Page $parallel 'index.php'
    $page = Post-Page $parallel @{csrf_token=(Get-Token $page);identity='test.user';password='TestPassword123!'} 'index.php'
    Assert-True ($page.Content -match 'test email recipient is not configured correctly') 'Invalid shared recipient did not fail explicitly.'
    Run-TestSql "UPDATE email_verification_limits SET last_attempt_at = 0 WHERE user_id = $testId; UPDATE users SET email = 'normal@example.com' WHERE id = $testId;"
    Set-Content -LiteralPath (Join-Path $testRoot 'secrets.php') -Value "<?php return ['resend_api_key' => 'test-only-key', 'resend_test_recipient' => ''];" -Encoding ASCII
    $page = Post-Page $parallel @{csrf_token=(Get-Token $page);identity='test.user';password='TestPassword123!'} 'index.php'
    $mail = Get-Content -LiteralPath (Join-Path $testRoot 'outbox.jsonl') -Tail 1 | ConvertFrom-Json
    Assert-True ($mail.to[0] -eq 'normal@example.com' -and $page.Content -notmatch 'Assignment test mode') 'Disabling shared delivery did not restore normal behavior.'
    Write-Output 'PASS: shared test mailbox for all three roles, unchanged account identities, masked destination, test warning, retained permissions, invalid setting rejection, and normal delivery after disabling override.'
} finally {
    if ($null -ne $server -and -not $server.HasExited) {
        Stop-Process -Id $server.Id
        $server.WaitForExit()
    }
    if ($null -ne $mailServer -and -not $mailServer.HasExited) {
        Stop-Process -Id $mailServer.Id
        $mailServer.WaitForExit()
    }
    if (Test-Path -LiteralPath $testRoot) {
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}
