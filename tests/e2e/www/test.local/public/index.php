<?php
// tests/e2e.sh calls this through httpd -> ProxyPassMatch -> the sidecar's 8501 pool.
session_start();
// Settings are read at run time, through a function of our own. Written directly, ini_get('memory_limit') is
// replaced by its value when opcache compiles the script, if the pool fixes that setting with php_admin_value, and
// the compiled script is shared by every pool of the php-fpm: the first pool to compile this file (after a restart
// of the sidecar: the site's pool) would then answer "512M" for the www pool too, which plays php74 in tests/e2e.sh.
function setting($name) { return ini_get($name); }
if (isset($_GET['warn'])) {
    trigger_error('php85-e2e warning', E_USER_WARNING);
}
$_SESSION['n'] = ($_SESSION['n'] ?? 0) + 1;
header('Content-Type: application/json');
echo json_encode([
    'php' => PHP_VERSION,
    'n' => $_SESSION['n'],
    'user' => $_SESSION['user'] ?? null,
    'system_disabled' => !function_exists('system'),
    'upload_max_filesize' => setting('upload_max_filesize'),
    'memory_limit' => setting('memory_limit'),
    'script' => $_SERVER['SCRIPT_FILENAME'] ?? null,
], JSON_UNESCAPED_SLASHES), "\n";
