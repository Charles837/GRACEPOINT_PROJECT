<?php
declare(strict_types=1);
$payload = json_decode(file_get_contents('php://input'), true);
header('Content-Type: application/json');
if ($_SERVER['REQUEST_METHOD'] !== 'POST'
    || ($_SERVER['HTTP_AUTHORIZATION'] ?? '') !== 'Bearer test-only-key'
    || !is_array($payload) || ($payload['from'] ?? '') !== 'onboarding@resend.dev'
    || !isset($payload['to'][0], $payload['text'], $payload['subject'])
    || !preg_match('/Your verification code is: ([0-9]{6})/', $payload['text'])) {
    http_response_code(400);
    echo json_encode(['message' => 'Invalid test request']);
    exit;
}
if (is_file(__DIR__ . '/fail-mail')) {
    http_response_code(403);
    echo json_encode(['message' => 'Simulated sender or recipient restriction']);
    exit;
}
if (is_file(__DIR__ . '/malformed-mail')) {
    echo '{"unexpected":"response"}';
    exit;
}
file_put_contents(__DIR__ . '/outbox.jsonl', json_encode($payload) . "\n", FILE_APPEND | LOCK_EX);
echo json_encode(['id' => bin2hex(random_bytes(16))]);
