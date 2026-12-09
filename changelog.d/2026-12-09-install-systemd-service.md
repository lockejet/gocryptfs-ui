### Features
- `install.sh` now configures and starts a systemd service by default:
  `gocryptfs-web.service`, listening on `127.0.0.1:30032` (user-level unit for `--user`,
  system-level unit for `--system`). `--uninstall` stops, disables and removes it first.
  New options: `--no-service`, `--service-scope user|system`, `--service-extra-args`,
  `--service-no-start`.
