# VirtualBox Windows 10 automation

This workflow creates `win10-auto.local` from its YAML definition, enables Windows OpenSSH, discovers the VM's primary IP address, and then uses your installed SoftwareClient to install the apps declared in `apps`.

## Run

1. Edit [`config/machines/win10-auto.local.yaml`](config/machines/win10-auto.local.yaml): set the Windows ISO path and the bridged adapter name. Ensure `vboxnet0` already exists if you retain the host-only adapter.
2. Set a strong local Windows password. It is never written to YAML or the generated inventory.

   ```bash
   export WIN10_VM_PASSWORD='replace-with-a-strong-password'
   ```

3. Create and bootstrap the VM:

   ```bash
   ./run-win10-auto.sh --skip-ansible
   ```

4. Install the SoftwareClient MSI in the Windows guest. Its expected executable path is `C:\Program Files\Software Client\SoftwareClient.exe`; change `software_client.executable` in the machine YAML if yours differs.

5. Install the configured apps:

   ```bash
   ./run-win10-apps.sh
   ```

The workflow needs VirtualBox, Python with PyYAML, Ansible, and `sshpass` (for the initial password-based SSH connection). On Debian/Ubuntu, install the SSH helper with `sudo apt install sshpass`. It can take a while because it performs a Windows installation.

Set `software_client.server_url` in the machine YAML only when you need to override the server configured by the MSI. The playbook uses `SoftwareClient.exe configure <url>` and then `SoftwareClient.exe install <app> -y`.

`autostart: true` applies VirtualBox's per-VM autostart setting. For it to start at host boot, the host must separately be configured with a VirtualBox autostart database and `vboxautostart-service`.
