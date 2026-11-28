<?php
declare(strict_types=1);
require_once __DIR__ . '/config.php';

const OTP_RESEND_SECONDS = 60;
const OTP_SEND_WINDOW_SECONDS = 900;
const OTP_MAX_SENDS = 5;

class EmailVerificationException extends RuntimeException {}

function send_verification_email(string $email, string $code, string $username): array {
    $path = __DIR__ . '/secrets.php';
    if (!is_file($path) || !is_readable($path)) {
        error_log('Verification email: secrets.php is missing or unreadable.');
        throw new EmailVerificationException('Verification email is not configured. Contact the administrator.');
    }
    try {
        $settings = require $path;
    } catch (ParseError $ex) {
        error_log('Verification email: secrets.php contains invalid PHP.');
        throw new EmailVerificationException('Verification email is not configured correctly. Contact the administrator.');
    }
    $key = is_array($settings) ? ($settings['resend_api_key'] ?? null) : null;
    $from = is_array($settings) ? ($settings['resend_from'] ?? 'onboarding@resend.dev') : null;
    if (!is_string($key) || trim($key) === '' || strpbrk($key, "\r\n") !== false
        || !is_string($from) || !filter_var($from, FILTER_VALIDATE_EMAIL)) {
        error_log('Verification email: invalid Resend settings.');
        throw new EmailVerificationException('Verification email is not configured correctly. Contact the administrator.');
    }
    $testRecipient = $settings['resend_test_recipient'] ?? '';
    if (!is_string($testRecipient) || ($testRecipient !== ''
        && (!filter_var($testRecipient, FILTER_VALIDATE_EMAIL) || str_ends_with(strtolower($testRecipient), '.test')))) {
        error_log('Verification email: invalid test recipient setting.');
        throw new EmailVerificationException('The test email recipient is not configured correctly. Contact the administrator.');
    }
    $recipient = $testRecipient !== '' ? $testRecipient : $email;
    if (!filter_var($recipient, FILTER_VALIDATE_EMAIL) || str_ends_with(strtolower($recipient), '.test')) {
        throw new EmailVerificationException('This account needs a real registered email address. Contact the administrator.');
    }
    if (!function_exists('curl_init')) {
        error_log('Verification email: the PHP cURL extension is unavailable.');
        throw new EmailVerificationException('The email service is unavailable on this server. Contact the administrator.');
    }

    $payload = json_encode([
        'from' => $from,
        'to' => [$recipient],
        'subject' => APP_NAME . ' sign-in verification code for ' . $username,
        'text' => "Account: $username\n\nYour verification code is: $code\n\nIt expires in " . OTP_VALID_MINUTES
            . " minutes. Do not share this code. If you did not request it, ignore this email.",
    ], JSON_THROW_ON_ERROR);
    $curl = curl_init('https://api.resend.com/emails');
    if ($curl === false) {
        error_log('Verification email: could not initialize cURL.');
        throw new EmailVerificationException('The email service is unavailable. Please try again later.');
    }
    curl_setopt_array($curl, [
        CURLOPT_POST => true,
        CURLOPT_POSTFIELDS => $payload,
        CURLOPT_HTTPHEADER => [
            'Authorization: Bearer ' . trim($key),
            'Content-Type: application/json',
            'Accept: application/json',
        ],
        CURLOPT_RETURNTRANSFER => true,
        CURLOPT_CONNECTTIMEOUT => 10,
        CURLOPT_TIMEOUT => 20,
        CURLOPT_SSL_VERIFYPEER => true,
        CURLOPT_SSL_VERIFYHOST => 2,
        CURLOPT_FOLLOWLOCATION => false,
    ]);
    if (PHP_OS_FAMILY === 'Windows' && defined('CURLSSLOPT_NATIVE_CA')) {
        curl_setopt($curl, CURLOPT_SSL_OPTIONS, CURLSSLOPT_NATIVE_CA);
    }
    $response = curl_exec($curl);
    $status = (int)curl_getinfo($curl, CURLINFO_HTTP_CODE);
    $curlError = curl_errno($curl);
    curl_close($curl);
    $result = is_string($response) ? json_decode($response, true) : null;
    if ($status < 200 || $status >= 300 || !is_array($result)
        || !isset($result['id']) || !is_string($result['id']) || $result['id'] === '') {
        error_log("Verification email: Resend request failed (HTTP $status, cURL $curlError).");
        throw new EmailVerificationException('Unable to send the verification email. Please try again later or contact the administrator.');
    }
    return ['email' => $recipient, 'test_delivery' => $testRecipient !== ''];
}

function request_email_verification(array $user, int $tries = 0): void {
    $pdo = db();
    $pdo->exec("CREATE TABLE IF NOT EXISTS email_verification_limits (
        user_id INTEGER PRIMARY KEY,
        last_attempt_at BIGINT NOT NULL DEFAULT 0,
        window_started_at BIGINT NOT NULL DEFAULT 0,
        send_count INTEGER NOT NULL DEFAULT 0
    )");
    $insert = db_is_sqlite() ? 'INSERT OR IGNORE' : 'INSERT IGNORE';
    $pdo->prepare("$insert INTO email_verification_limits (user_id) VALUES (?)")->execute([$user['id']]);
    $now = time();
    $cutoff = $now - OTP_SEND_WINDOW_SECONDS;
    $reserve = $pdo->prepare("UPDATE email_verification_limits SET
        last_attempt_at = ?,
        send_count = CASE WHEN window_started_at <= ? THEN 1 ELSE send_count + 1 END,
        window_started_at = CASE WHEN window_started_at <= ? THEN ? ELSE window_started_at END
        WHERE user_id = ? AND last_attempt_at <= ?
        AND (window_started_at <= ? OR send_count < ?)");
    $reserve->execute([$now, $cutoff, $cutoff, $now, $user['id'], $now - OTP_RESEND_SECONDS, $cutoff, OTP_MAX_SENDS]);
    if ($reserve->rowCount() !== 1) {
        throw new EmailVerificationException('Please wait at least 60 seconds between code requests. You can request at most 5 codes per account in 15 minutes.');
    }

    unset($_SESSION['pending_2fa'], $_SESSION['dev_otp']);
    $code = (string)random_int(100000, 999999);
    $delivery = send_verification_email($user['email'], $code, $user['username']);
    $sentAt = time();
    $_SESSION['pending_2fa'] = [
        'user_id' => (int)$user['id'],
        'otp_hash' => password_hash($code, PASSWORD_DEFAULT),
        'expires' => $sentAt + OTP_VALID_MINUTES * 60,
        'tries' => $tries,
        'email' => $user['email'],
        'delivery_email' => $delivery['email'],
        'test_delivery' => $delivery['test_delivery'],
        'sent_at' => $sentAt,
    ];
}
