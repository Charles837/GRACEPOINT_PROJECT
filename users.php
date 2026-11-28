<?php
require_once __DIR__ . '/config.php';
require_role(['Admin']);
$error = '';
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    verify_csrf();
    $action = $_POST['action'] ?? 'create';
    if (in_array($action, ['delete', 'restore'], true)) {
        $userId = filter_var($_POST['user_id'] ?? null, FILTER_VALIDATE_INT, ['options' => ['min_range' => 1]]);
        if ($userId === false) {
            $error = 'Select a valid user account.';
        } elseif ($action === 'delete' && $userId === (int)$_SESSION['user']['id']) {
            $error = 'You cannot delete your own account.';
        } else {
            $active = $action === 'restore' ? 1 : 0;
            $stmt = db()->prepare("UPDATE users SET is_active = ? WHERE id = ? AND is_active = ?");
            $stmt->execute([$active, $userId, 1 - $active]);
            if ($stmt->rowCount() !== 1) {
                $error = 'The account was not found or its status has already changed. Refresh the page and try again.';
            } else {
                set_flash('success', $action === 'delete'
                    ? 'User deleted. The account is preserved and can be restored below.'
                    : 'User restored. The account can sign in again.');
                header('Location: users.php'); exit;
            }
        }
    } elseif ($action === 'create') {
        $name = trim((string)($_POST['full_name'] ?? ''));
        $username = trim((string)($_POST['username'] ?? ''));
        $email = trim((string)($_POST['email'] ?? ''));
        $password = (string)($_POST['password'] ?? '');
        $role = (string)($_POST['role'] ?? 'Church Secretary');
        if ($name === '' || !preg_match('/^[a-zA-Z0-9_.-]{3,50}$/', $username) || !filter_var($email, FILTER_VALIDATE_EMAIL) || strlen($password) < 10 || !in_array($role, ['Admin','Pastor','Church Secretary'], true)) {
            $error = 'Check the details. Username must be 3–50 characters, email must be valid, and password must be at least 10 characters.';
        } else {
            try {
                $stmt = db()->prepare("INSERT INTO users (full_name, username, email, password_hash, role) VALUES (?, ?, ?, ?, ?)");
                $stmt->execute([$name, $username, $email, password_hash($password, PASSWORD_DEFAULT), $role]);
                set_flash('success', 'Church user account created successfully.');
                header('Location: users.php'); exit;
            } catch (PDOException $ex) {
                if (!in_array($ex->getCode(), ['23000', '23505'], true)) throw $ex;
                $error = 'That username or email address is already in use, including deleted accounts. Restore the existing account if needed.';
            }
        }
    } else {
        $error = 'Unknown user management action.';
    }
}
$users = db()->query("SELECT id, full_name, username, email, role, is_active FROM users ORDER BY created_at DESC, id DESC")->fetchAll();
$activeUsers = array_filter($users, fn(array $u): bool => (int)$u['is_active'] === 1);
$deletedUsers = array_filter($users, fn(array $u): bool => (int)$u['is_active'] === 0);
$flash = take_flash();
?>
<!doctype html>
<html lang="en">
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>User management | GracePoint Church</title><link rel="stylesheet" href="assets/style.css"></head>
<body class="app-page">
<aside class="sidebar">
    <a class="sidebar-brand" href="dashboard.php"><span class="cross-mark">✝</span><span>GRACEPOINT<small>CHURCH COMMUNITY</small></span></a>
    <p class="sidebar-label">CHURCH WORKSPACE</p>
    <nav><a class="nav-item" href="dashboard.php"><span>⌂</span> Overview</a><a class="nav-item active" href="users.php"><span>♙</span> User management</a></nav>
    <div class="sidebar-bottom"><a class="nav-item logout-link" href="logout.php"><span>↪</span> Sign out</a></div>
</aside>
<main class="main-content">
    <header class="topbar">
        <div><p class="eyebrow">ADMINISTRATION</p><h1>Church users<span>.</span></h1><p class="subhead">Create accounts, assign roles, and delete or restore users.</p></div>
        <a class="secondary-button" href="dashboard.php">← Dashboard</a>
    </header>
    <?php if ($flash): ?><div class="alert <?= e($flash['type']) ?>"><?= e($flash['message']) ?></div><?php endif; ?>
    <?php if ($error): ?><div class="alert error"><?= e($error) ?></div><?php endif; ?>
    <div class="users-layout">
        <section class="panel create-user">
            <p class="eyebrow">ADD TO THE TEAM</p><h3>Create church account</h3>
            <form method="post">
                <input type="hidden" name="csrf_token" value="<?= e(csrf_token()) ?>">
                <input type="hidden" name="action" value="create">
                <label>Full name</label><input name="full_name" maxlength="100" required placeholder="Full name">
                <label>Username</label><input name="username" minlength="3" maxlength="50" pattern="[a-zA-Z0-9_.-]+" required placeholder="e.g. ama.k">
                <label>Email address</label><input name="email" type="email" required placeholder="name@example.com">
                <label>Temporary password</label><input name="password" type="password" minlength="10" required placeholder="At least 10 characters">
                <label>Role</label><select name="role"><option>Church Secretary</option><option>Pastor</option><option>Admin</option></select>
                <button class="primary-button" type="submit">Create account <span>→</span></button>
            </form>
            <p class="hint">Share temporary credentials privately. Ask users to change their password before production use.</p>
        </section>
        <div class="user-directories">
            <?php foreach (['active' => $activeUsers, 'deleted' => $deletedUsers] as $status => $accounts): ?>
            <section class="panel directory-panel" id="<?= e($status) ?>-users">
                <div class="panel-heading">
                    <div><p class="eyebrow">CHURCH STAFF</p><h3><?= $status === 'active' ? 'Active users' : 'Deleted users' ?></h3></div>
                    <span class="role-pill"><?= count($accounts) ?> accounts</span>
                </div>
                <?php if ($status === 'deleted'): ?><p class="hint">Deleted accounts remain in the database and cannot access the portal. Restore an account to allow sign-in again.</p><?php endif; ?>
                <div class="table-scroll">
                    <table>
                        <thead><tr><th>Person</th><th>Username</th><th>Role</th><th>Action</th></tr></thead>
                        <tbody>
                        <?php foreach ($accounts as $u): ?>
                            <tr>
                                <td><b><?= e($u['full_name']) ?></b><small><?= e($u['email']) ?></small></td>
                                <td><?= e($u['username']) ?></td>
                                <td><span class="table-role"><?= e($u['role']) ?></span></td>
                                <td>
                                    <?php if ((int)$u['id'] === (int)$_SESSION['user']['id']): ?>
                                        <span class="muted">Your account</span>
                                    <?php else: ?>
                                        <form method="post" <?php if ($status === 'active'): ?>onsubmit="return confirm('Delete this user? Their account will be preserved and can be restored.');"<?php endif; ?>>
                                            <input type="hidden" name="csrf_token" value="<?= e(csrf_token()) ?>">
                                            <input type="hidden" name="action" value="<?= $status === 'active' ? 'delete' : 'restore' ?>">
                                            <input type="hidden" name="user_id" value="<?= (int)$u['id'] ?>">
                                            <button class="secondary-button <?= $status === 'active' ? 'delete-user-button' : '' ?>" type="submit" aria-label="<?= e(($status === 'active' ? 'Delete ' : 'Restore ') . $u['username']) ?>"><?= $status === 'active' ? 'Delete' : 'Restore' ?></button>
                                        </form>
                                    <?php endif; ?>
                                </td>
                            </tr>
                        <?php endforeach; ?>
                        <?php if (!$accounts): ?><tr><td colspan="4">No <?= e($status) ?> users.</td></tr><?php endif; ?>
                        </tbody>
                    </table>
                </div>
            </section>
            <?php endforeach; ?>
        </div>
    </div>
    <footer class="app-footer"><span>GRACEPOINT CHURCH · USER MANAGEMENT</span><span>ADMIN ONLY</span></footer>
</main>
</body>
</html>
