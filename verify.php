<?php
require_once __DIR__ . '/email.php';
unset($_SESSION['dev_otp']);
if (empty($_SESSION['pending_2fa'])) { header('Location: index.php'); exit; }
$pending = $_SESSION['pending_2fa'];
if (!isset($pending['sent_at'])) {
    unset($_SESSION['pending_2fa']);
    set_flash('error', 'Email verification has been updated. Please sign in again.');
    header('Location: index.php'); exit;
}
if (time() >= $pending['expires'] || $pending['tries'] >= 5) {
    unset($_SESSION['pending_2fa']);
    set_flash('error', time() >= $pending['expires']
        ? 'Your code expired. Please sign in again.'
        : 'Too many incorrect codes. Please sign in again.');
    header('Location: index.php'); exit;
}
$stmt = db()->prepare("SELECT id, full_name, username, email, role FROM users WHERE id = ? AND is_active = 1 LIMIT 1");
$stmt->execute([$pending['user_id']]);
$user = $stmt->fetch();
if (!$user || $user['email'] !== $pending['email']) {
    unset($_SESSION['pending_2fa']);
    set_flash('error', 'Your account is unavailable or its email has changed. Please sign in again.');
    header('Location: index.php'); exit;
}
$error = '';
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    verify_csrf();
    $action = $_POST['action'] ?? 'verify';
    if ($action === 'resend') {
        try {
            request_email_verification($user, $pending['tries']);
            set_flash('success', 'A new code has been requested. Check your inbox and spam folder. Only the newest code will work.');
            header('Location: verify.php'); exit;
        } catch (EmailVerificationException $ex) {
            if (empty($_SESSION['pending_2fa'])) {
                set_flash('error', $ex->getMessage() . ' Please sign in again to request another code.');
                header('Location: index.php'); exit;
            }
            $error = $ex->getMessage();
        }
    } elseif ($action === 'verify') {
        $code = $_POST['code'] ?? '';
        $_SESSION['pending_2fa']['tries']++;
        if (!is_string($code) || !preg_match('/^[0-9]{6}$/D', $code) || !password_verify($code, $pending['otp_hash'])) {
            if ($_SESSION['pending_2fa']['tries'] >= 5) {
                unset($_SESSION['pending_2fa']);
                set_flash('error', 'Too many incorrect codes. Please sign in again.');
                header('Location: index.php'); exit;
            }
            $error = 'That code is not correct. Please try again.';
        } else {
            session_regenerate_id(true);
            $_SESSION['user'] = [
                'id' => (int)$user['id'], 'full_name' => $user['full_name'],
                'username' => $user['username'], 'email' => $user['email'], 'role' => $user['role'],
            ];
            unset($_SESSION['pending_2fa']);
            set_flash('success', 'Verification complete. Welcome to the church portal.');
            header('Location: dashboard.php'); exit;
        }
    } else {
        $error = 'Unknown verification action.';
    }
}
$flash = take_flash();
$maskedEmail = preg_replace('/(^.).*(@.*$)/', '$1••••$2', $pending['delivery_email'] ?? $pending['email']);
$wait = max(0, OTP_RESEND_SECONDS - (time() - $pending['sent_at']));
?>
<!doctype html>
<html lang="en">
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Verify identity | GracePoint Church</title><link rel="stylesheet" href="assets/style.css"></head>
<body class="login-page verify-page">
<main class="verify-card">
    <a class="back-link" href="logout.php?cancel=1">← Back to sign in</a>
    <div class="cross-mark big-cross">✝</div>
    <p class="eyebrow">SECURITY CHECK · STEP 2 OF 2</p>
    <h1>Confirm it's you<span>.</span></h1>
    <?php if (!empty($pending['test_delivery'])): ?><div class="alert error">Assignment test mode: verification emails for all accounts go to a shared test mailbox. This does not verify each user's personal email.</div><?php endif; ?>
    <p class="intro">We requested an email with a six-digit verification code for <b><?= e($maskedEmail) ?></b>. Check your inbox and spam folder.</p>
    <?php if ($flash): ?><div class="alert <?= e($flash['type']) ?>"><?= e($flash['message']) ?></div><?php endif; ?>
    <?php if ($error): ?><div class="alert error"><?= e($error) ?></div><?php endif; ?>
    <form method="post">
        <input type="hidden" name="csrf_token" value="<?= e(csrf_token()) ?>">
        <input type="hidden" name="action" value="verify">
        <label for="code">Verification code</label>
        <input class="otp-input" id="code" name="code" type="text" inputmode="numeric" pattern="[0-9]{6}" maxlength="6" placeholder="000000" autocomplete="one-time-code" required autofocus>
        <p class="hint">Each code expires <?= OTP_VALID_MINUTES ?> minutes after it is sent. Only the newest code works.</p>
        <button class="primary-button" type="submit">Verify & enter <span>→</span></button>
    </form>
    <form method="post" class="resend-form">
        <input type="hidden" name="csrf_token" value="<?= e(csrf_token()) ?>">
        <input type="hidden" name="action" value="resend">
        <button class="secondary-button" type="submit" id="resend-button" data-wait="<?= $wait ?>" <?= $wait > 0 ? 'disabled' : '' ?>>Resend code<?= $wait > 0 ? ' (' . $wait . 's)' : '' ?></button>
    </form>
    <p class="tiny-note">Keep your code private. Church staff will never ask you to share it.</p>
</main>
<script>
const resendButton = document.getElementById('resend-button');
let wait = Number(resendButton.dataset.wait);
if (wait > 0) {
    const timer = setInterval(() => {
        wait--;
        resendButton.disabled = wait > 0;
        resendButton.textContent = wait > 0 ? `Resend code (${wait}s)` : 'Resend code';
        if (wait <= 0) clearInterval(timer);
    }, 1000);
}
</script>
</body>
</html>
