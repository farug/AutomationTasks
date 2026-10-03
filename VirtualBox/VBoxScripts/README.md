# VirtualBox Windows automation

The general Windows script creates a new Windows VM from a named YAML definition. It does not clone an existing VM. Machine definitions live in `config/machines`, and the filename (without `.yaml` or `.yml`) must match the YAML `name` value.

## Existing Ansible workflow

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

## General YAML-driven VM creation

Run the general Windows script with the machine name:

```bash
export WIN10_VM_PASSWORD='replace-with-a-strong-password'
./Windows10_General/windows10General.sh win10-auto.local
```

For example, this command resolves and parses `config/machines/MyWindowsVM.yaml`, then creates a new VM named `MyWindowsVM`:

```bash
./Windows10_General/windows10General.sh MyWindowsVM
```

Both `.yaml` and `.yml` extensions are supported, but a machine must not have both. The script verifies the requested name against the YAML `name` value and rejects non-Windows or incomplete definitions before creating anything in VirtualBox.

The YAML controls the VM OS type, hardware, storage, network adapters, unattended Windows settings, and startup timing. The `software_client` section is optional; when present, it can install the MSI and the applications listed in `apps`. Keep the Windows password out of YAML—the `unattended_install.password_env` field names the environment variable the script reads.

`boot_order` may contain one to four entries. The script reads the list length from YAML and fills unused VirtualBox boot positions with `none`.

The general loader accepts any YAML structure and returns the same structure as JSON:

```bash
python3 tools/yaml_config_loader.py config/machines/Ubuntu22.04-01.yaml
```

For shell-oriented output, it flattens nested keys and list indexes into variable names. A prefix prevents generic YAML keys such as `PATH` from replacing common shell variables:

```bash
python3 tools/yaml_config_loader.py \
  config/machines/win10-auto.local.yaml \
  --format env \
  --prefix VM
```

For example, `hardware.memory_mb` becomes `VM_HARDWARE_MEMORY_MB`, while the first network adapter's mode becomes `VM_NETWORK_ADAPTERS_0_MODE`. Lists also produce a `_COUNT` variable. Use `--expand-env` when all string values should expand `$VARIABLE` and `~` references.

`windows10General.sh` consumes the general loader's NUL-delimited output directly and maps only the fields it uses. No separate Windows configuration parser is required.

Set `software_client.server_url` in the machine YAML when you need to override the server configured by the MSI. After installing and optionally configuring SoftwareClient, the standalone script installs every application listed under `apps` by running `SoftwareClient.exe install <app> -y`. An empty or omitted `apps` list skips this step. The Ansible playbook uses the same command.

## VBoxAutostart

`autostart: true` means the VM must start during host boot. VirtualBox requires a host autostart database before it permits that setting. Configure the database and the `vboxautostart-service` before provisioning, following your distribution's VirtualBox package documentation. At minimum, every VM owner must set the database path with:

```bash
VBoxManage setproperty autostartdbpath /path/to/the/autostart-database
```

On Linux, the database directory, the service policy that allows the VM owner, and the enabled `vboxautostart-service` must all refer to the same database. VirtualBox documents these as required host-level prerequisites for VM autostart. If you do not need startup on host boot, set `autostart: false` in the machine YAML.
