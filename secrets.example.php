<?php
if (realpath($_SERVER['SCRIPT_FILENAME'] ?? '') === __FILE__) {
    http_response_code(403);
    exit('Access denied.');
}

return [
    'resend_api_key' => 'REPLACE_WITH_YOUR_RESEND_API_KEY',
    'resend_from' => 'onboarding@resend.dev',
    // Assignment testing only: set to a shared mailbox; leave empty for normal delivery.
    'resend_test_recipient' => '',
];
