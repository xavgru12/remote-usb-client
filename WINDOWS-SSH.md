# SSH from the Ubuntu PC to this Windows client

The Ubuntu PC (`192.168.1.51`, also the USB/IP relay) reaches this machine
(`ECM202UG3333ZB4`, `192.168.1.158`) over SSH: `ssh win` runs commands, and an
rclone SFTP mount makes `C:\code` available at `~/windows/code` (the OpenCode
build bridge, set up from `C:\code\parker-agents-setup`). The login is the
**domain account** `eu\gruberx`, authenticated with a key.

This document describes the outage of 2026-12-11: what it looked like, how it
was narrowed down, the cause, and what to check next time.

## Summary

- **Cause:** Windows OpenSSH needs the **domain controller** to log in a domain
  account. At home the domain controller is only reachable while the company
  connection (VPN/Zscaler) is up. Without it, every SSH login as `gruberx`
  fails, although the SSH server itself is fine.
- **Fix:** connect the VPN, then check with `nltest /dsgetdc:eu`.
- Reinstalling OpenSSH or re-running the bridge setup does **not** help.

## Symptoms

On the Ubuntu PC:

```
$ ssh win whoami
Connection reset by 192.168.1.158 port 22
```

- The mount fails as well: `ls ~/windows/code` gives `Input/output error`, and
  the `opencode-win-mount.service` journal shows `couldn't connect SSH: ssh:
  handshake failed: ... read: connection reset by peer`.
- After the `sshd_config` change below, the symptom moved: the key is accepted
  (`Authenticated to 192.168.1.158 ... using "publickey"`), then the session
  dies with `client_loop: send disconnect: Broken pipe`.

## Diagnosis

1. **Network and port are fine:** `ping` answers, TCP 22 is open.
2. **The handshake is fine:** `ssh -vvv win exit` shows the key exchange, the
   unchanged host key and `SSH2_MSG_SERVICE_ACCEPT received`. The connection is
   reset as soon as the client sends its first login request
   (`send packet: type 50`), before any key is checked.
3. **sshd answers other user names normally:** a made-up user gets the usual
   refusal and is logged as `Invalid user nosuchuser4711`:

   ```
   $ ssh -o PreferredAuthentications=none nosuchuser4711@192.168.1.158
   nosuchuser4711@192.168.1.158: Permission denied (publickey,password,keyboard-interactive).
   ```

4. **Only the real account fails, and silently:** in
   `Get-WinEvent -LogName OpenSSH/Operational` the made-up user appears, but
   the attempts as `gruberx` leave **no entry at all**: the process handling
   the connection ends while it resolves the account. The last successful
   login was the day before (2026-12-10 15:54).
5. **The domain controller is unreachable:**

   ```
   PS> nltest /dsgetdc:eu
   Getting DC name failed: Status = 1355 0x54b ERROR_NO_SUCH_DOMAIN
   ```

## Cause

For a domain account, Windows OpenSSH needs the domain controller twice:

1. **During login, for the account's groups.** The default `sshd_config` ends
   with `Match Group administrators` (administrators read their keys from
   `C:\ProgramData\ssh\administrators_authorized_keys`), so sshd has to find
   out whether `gruberx` is in the Administrators group. It is now; it was a
   standard user when the bridge was set up on 2026-12-04. Without the domain
   controller this lookup ends the connection: `Connection reset`, nothing
   logged.
2. **After login, for the session's logon token.** Even with the group check
   out of the way, Windows can't create a token for a domain account without
   the domain controller: `Broken pipe` right after authentication.

With the VPN connected, `nltest /dsgetdc:eu` finds the domain controller (on
2026-12-11: `DC: \\SAG013`, `Address: \\100.64.1.3`) and SSH works again. The
rclone mount recovers by itself.

## Changes made on Windows (2026-12-11)

| Change | Effect |
|--------|--------|
| Re-ran `C:\code\parker-agents-setup\opencode-windows-setup.ps1` (elevated) | OpenSSH was already installed, so nothing was reinstalled. Because `gruberx` is now an administrator, the bridge key was added to `C:\ProgramData\ssh\administrators_authorized_keys`. `C:\Users\gruberx\.ssh\authorized_keys` is unchanged. |
| `C:\ProgramData\ssh\sshd_config` line 87: `Match Group administrators` → `Match User gruberx` (backup: `sshd_config.bak`) | Login no longer needs the group lookup; `gruberx` still reads its key from the protected admin file. Side effect: other administrator accounts on this machine would use their own `authorized_keys` instead. |

The `sshd_config` change can stay. To undo it (elevated PowerShell):

```powershell
Copy-Item "$env:ProgramData\ssh\sshd_config.bak" "$env:ProgramData\ssh\sshd_config" -Force
Restart-Service sshd
```

## If SSH fails again

On Windows (elevated PowerShell):

```powershell
nltest /dsgetdc:eu                    # must print a DC name; if not, connect the VPN
Get-Service sshd                      # must be Running
Get-WinEvent -LogName OpenSSH/Operational -MaxEvents 15 | Format-List TimeCreated, Message
```

On the Ubuntu PC:

```bash
ssh -v win exit 2>&1 | tail -5        # how far does the login get?
ssh -o PreferredAuthentications=none nosuchuser@192.168.1.158   # "Permission denied" = sshd itself is fine
```

| Symptom | Cause / fix |
|---------|-------------|
| `Connection refused` | sshd is not running: `Start-Service sshd`. |
| `Connection reset` right after `SSH2_MSG_SERVICE_ACCEPT` | Domain controller unreachable (group check for `Match Group`): connect the VPN. |
| `Authenticated ... using "publickey"`, then `Broken pipe` | Domain controller unreachable (no logon token): connect the VPN. |
| `Permission denied (publickey)` | The key is not where sshd looks: administrators use `C:\ProgramData\ssh\administrators_authorized_keys`, other accounts `C:\Users\<user>\.ssh\authorized_keys`. Re-run `opencode-windows-setup.ps1`. |
| `~/windows/code` gives `Input/output error` | The mount uses the same SSH login. It recovers once SSH works; otherwise `systemctl --user restart opencode-win-mount.service`. |
