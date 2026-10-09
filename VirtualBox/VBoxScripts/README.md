# VirtualBox VM automation

The general provisioning scripts create new VMs from named definitions; they
do not clone existing VMs. Machine definitions are grouped by operating-system
family in `config/machines/windows.node.yml` and
`config/machines/ubuntu.node.yml`. Each definition is stored under `machines`
using the VM name as its key.

## Provision VMs with Ansible inventory

The provisioning inventory treats each entry as a VM to create on the local
VirtualBox host. Select an inventory group with the required `machine_type`
extra variable. Optionally combine it with Ansible's `--limit` option to select
one machine from that group. The playbook validates the inventory entry against
its machine YAML, chooses the provisioning script declared there, and skips a
VM that is already registered in VirtualBox.

From `VirtualBox/VBoxScripts`, set the password environment variable named by
the Windows 10 machine definition and provision the `windows` group:

```bash
export WIN10_VM_PASSWORD='replace-with-a-strong-password'
ansible-playbook \
  -i ansible/inventory/provisioning.ini \
  ansible/playbooks/provision-vms.yaml \
  -e machine_type=windows
```

To provision only one inventory host:

```bash
ansible-playbook \
  -i ansible/inventory/provisioning.ini \
  ansible/playbooks/provision-vms.yaml \
  -e machine_type=windows \
  --limit win10-auto.local
```

To provision the Ubuntu group:

```bash
export UBUNTU_VM_PASSWORD='replace-with-a-strong-password'
ansible-playbook \
  -i ansible/inventory/provisioning.ini \
  ansible/playbooks/provision-vms.yaml \
  -e machine_type=ubuntu
```

Use `-e machine_type=ubuntu --limit Ubuntu22.04-01` to select only the current
Ubuntu machine. Omitting `--limit` selects every host in the requested group.
The `machine_type` variable is mandatory and must name an inventory group such
as `windows` or `ubuntu`.

Ansible runs provisioning on the local machine, not inside the guest. Hosts
are processed one at a time to avoid competing disk and ISO operations. Add a
host under the appropriate group in
`ansible/inventory/provisioning.ini`, reference the appropriate node file, and
add a same-named key under that file's `machines` mapping. The inventory
hostname, `machine_key`, YAML `name`, and operating-system group must agree.
The provisioning script is selected by each machine definition, so different
Windows versions can share `windows.node.yml` and the `windows` inventory
group.

For Windows 10, `windows10General.sh` performs the unattended installation and
then installs the configured SoftwareClient MSI and applications through
VirtualBox guest control. No generated guest inventory or second Ansible
playbook is required.

The workflow needs VirtualBox, Python with PyYAML, and Ansible. A Windows
installation can take a while.

## General YAML-driven VM creation

Run the general Windows script with the machine name:

```bash
export WIN10_VM_PASSWORD='replace-with-a-strong-password'
./Windows10_General/windows10General.sh win10-auto.local
```

For example, after adding a `machines.MyWindowsVM` entry to
`config/machines/windows.node.yml`, this command selects it and creates a new
VM named `MyWindowsVM`:

```bash
./Windows10_General/windows10General.sh MyWindowsVM
```

Both `windows.node.yaml` and `windows.node.yml` catalog names are supported,
but both must not exist at the same time. The script verifies the requested
machine key against the selected definition's `name` value and rejects
non-Windows or incomplete definitions before creating anything in VirtualBox.

The YAML controls the VM OS type, hardware, storage, network adapters, unattended Windows settings, and startup timing. The `software_client` section is optional; when present, it can install the MSI and the applications listed in `apps`. Keep the Windows password out of YAML—the `unattended_install.password_env` field names the environment variable the script reads.

`boot_order` may contain one to four entries. The script reads the list length from YAML and fills unused VirtualBox boot positions with `none`.

The general loader accepts any YAML structure and returns the same structure as JSON:

```bash
python3 tools/yaml_config_loader.py \
  config/machines/ubuntu.node.yml \
  --select machines \
  --select Ubuntu22.04-01
```

For shell-oriented output, it flattens nested keys and list indexes into variable names. A prefix prevents generic YAML keys such as `PATH` from replacing common shell variables:

```bash
python3 tools/yaml_config_loader.py \
  config/machines/windows.node.yml \
  --select machines \
  --select win10-auto.local \
  --format env \
  --prefix VM
```

For example, `hardware.memory_mb` becomes `VM_HARDWARE_MEMORY_MB`, while the first network adapter's mode becomes `VM_NETWORK_ADAPTERS_0_MODE`. Lists also produce a `_COUNT` variable. Use `--expand-env` when all string values should expand `$VARIABLE` and `~` references.

`windows10General.sh` consumes the general loader's NUL-delimited output directly and maps only the fields it uses. No separate Windows configuration parser is required.

The Ubuntu script uses the same machine-key convention and accepts either
`ubuntu.node.yaml` or `ubuntu.node.yml`. Set the password environment variable
named by `unattended_install.password_env`, then pass the machine key:

```bash
export UBUNTU_VM_PASSWORD='replace-with-a-strong-password'
./Ubuntu22-04General/Ubuntu22-04General.sh Ubuntu22.04-01
```

The Ubuntu definition controls its hardware, storage, boot order, network
adapters, unattended installation, and startup mode. The `apps` list is
reserved for a future guest-configuration stage and is not installed during
VM creation.

Before creating an Ubuntu VM, the script asks VirtualBox to detect unattended
installation support in the configured ISO. Some VirtualBox builds return
`NS_ERROR_NOT_IMPLEMENTED` for this detection command; the script warns and
continues only for that result. Other detection failures remain fatal. The
script attaches the virtual hard disk, then lets `VBoxManage unattended
install` manage the installation ISO, auxiliary media, and VM startup. The
default Ubuntu template uses BIOS firmware for broad compatibility with Ubuntu
22.04 installation media.

VirtualBox requires unattended-install locales in `language_COUNTRY` form,
such as `en_US`. The Ubuntu script also normalizes common Linux locale values,
so `en_US.UTF-8` is passed to VirtualBox as `en_US`.

VirtualBox also requires `unattended_install.hostname` to be a fully qualified
domain name, such as `ubuntu2204-01.local`. The first part identifies the
machine, while the remaining part identifies its DNS namespace. The domain
does not need to be a public Internet domain, but it should match the local DNS
or naming convention used by the network. The `.local` suffix is commonly used
for multicast DNS on local networks; replace it with the environment's actual
domain when one exists.

If provisioning fails after VirtualBox registers the VM, inspect it before
retrying. Unregister it while keeping its files with:

```bash
VBoxManage unregistervm Ubuntu22.04-01
```

To remove the failed VM and permanently delete its attached virtual disks and
other files instead, use `VBoxManage unregistervm Ubuntu22.04-01 --delete`.
The provisioning script never performs this destructive cleanup automatically.

Set `software_client.server_url` in the machine YAML when you need to override
the server configured by the MSI. After installing and optionally configuring
SoftwareClient, `windows10General.sh` installs every application listed under
`apps` by running `SoftwareClient.exe install <app> -y`. An empty or omitted
`apps` list skips this step.

## VBoxAutostart

`autostart: true` means the VM must start during host boot. VirtualBox requires a host autostart database before it permits that setting. Configure the database and the `vboxautostart-service` before provisioning, following your distribution's VirtualBox package documentation. At minimum, every VM owner must set the database path with:

```bash
VBoxManage setproperty autostartdbpath /path/to/the/autostart-database
```

On Linux, the database directory, the service policy that allows the VM owner, and the enabled `vboxautostart-service` must all refer to the same database. VirtualBox documents these as required host-level prerequisites for VM autostart. If you do not need startup on host boot, set `autostart: false` in the machine YAML.
