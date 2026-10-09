#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
VBOX_SCRIPTS_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
MACHINES_DIR="$VBOX_SCRIPTS_DIR/config/machines"
CONFIG_LOADER="$VBOX_SCRIPTS_DIR/tools/yaml_config_loader.py"

require_config_value() {
    local variable_name="$1"
    local yaml_path="$2"
    if [ -z "${!variable_name:-}" ]; then
        echo "ERROR: required YAML value is missing or empty: $yaml_path" >&2
        exit 1
    fi
}

require_non_negative_integer() {
    local value="$1"
    local yaml_path="$2"
    if [[ ! "$value" =~ ^[0-9]+$ ]]; then
        echo "ERROR: $yaml_path must be a non-negative integer." >&2
        exit 1
    fi
}

require_positive_integer() {
    local value="$1"
    local yaml_path="$2"
    require_non_negative_integer "$value" "$yaml_path"
    if [ "$value" -eq 0 ]; then
        echo "ERROR: $yaml_path must be greater than zero." >&2
        exit 1
    fi
}

require_boolean() {
    local value="$1"
    local yaml_path="$2"
    if [ "$value" != "true" ] && [ "$value" != "false" ]; then
        echo "ERROR: $yaml_path must be true or false." >&2
        exit 1
    fi
}

expand_home_path() {
    case "$1" in
        '~') printf '%s\n' "$HOME" ;;
        '~/'*) printf '%s/%s\n' "$HOME" "${1#\~/}" ;;
        '$HOME') printf '%s\n' "$HOME" ;;
        '$HOME/'*) printf '%s/%s\n' "$HOME" "${1#\$HOME/}" ;;
        *) printf '%s\n' "$1" ;;
    esac
}

if [ "$#" -ne 1 ]; then
    echo "Usage: $0 <machine-name>" >&2
    echo "Example: $0 Ubuntu22.04-01" >&2
    exit 2
fi

MACHINE_NAME="$1"
if [[ ! "$MACHINE_NAME" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    echo "ERROR: machine name may contain only letters, numbers, dots, underscores, and hyphens." >&2
    exit 2
fi

YAML_CONFIG="$MACHINES_DIR/ubuntu.node.yaml"
YML_CONFIG="$MACHINES_DIR/ubuntu.node.yml"
if [ -f "$YAML_CONFIG" ] && [ -f "$YML_CONFIG" ]; then
    echo "ERROR: both ubuntu.node.yaml and ubuntu.node.yml exist. Keep only one." >&2
    exit 1
elif [ -f "$YAML_CONFIG" ]; then
    CONFIG_FILE="$YAML_CONFIG"
elif [ -f "$YML_CONFIG" ]; then
    CONFIG_FILE="$YML_CONFIG"
else
    echo "ERROR: Ubuntu machine catalog not found." >&2
    echo "Expected: $YAML_CONFIG (or $YML_CONFIG)" >&2
    exit 1
fi

command -v python3 >/dev/null 2>&1 || { echo "ERROR: python3 is required." >&2; exit 1; }
python3 -c 'import yaml' >/dev/null 2>&1 || { echo "ERROR: Python package PyYAML is required." >&2; exit 1; }
[ -f "$CONFIG_LOADER" ] || { echo "ERROR: configuration loader not found: $CONFIG_LOADER" >&2; exit 1; }

CONFIG_VALUES_FILE="$(mktemp "${TMPDIR:-/tmp}/ubuntu-config.XXXXXX")"
cleanup_config_values() {
    rm -f -- "$CONFIG_VALUES_FILE"
}
trap cleanup_config_values EXIT

python3 "$CONFIG_LOADER" "$CONFIG_FILE" \
    --select machines \
    --select "$MACHINE_NAME" \
    --format nul \
    --prefix VM > "$CONFIG_VALUES_FILE"
while IFS= read -r -d '' config_key && IFS= read -r -d '' config_value; do
    if [[ ! "$config_key" =~ ^VM_[A-Z0-9_]+$ ]]; then
        echo "ERROR: parser returned an invalid variable name: $config_key" >&2
        exit 1
    fi
    printf -v "$config_key" '%s' "$config_value"
done < "$CONFIG_VALUES_FILE"
cleanup_config_values
trap - EXIT

require_config_value VM_NAME name
require_config_value VM_TYPE type
if [ "$VM_NAME" != "$MACHINE_NAME" ]; then
    echo "ERROR: requested machine '$MACHINE_NAME' does not match YAML name '$VM_NAME'." >&2
    exit 1
fi
if [ "$VM_TYPE" != "deb" ]; then
    echo "ERROR: $CONFIG_FILE is not an Ubuntu/Debian machine configuration (type: $VM_TYPE)." >&2
    exit 1
fi

REQUIRED_CONFIG_VALUES=(
    "VM_OS_TYPE:os_type"
    "VM_ISO_PATH:iso_path"
    "VM_BASE_FOLDER:base_folder"
    "VM_HARDWARE_MEMORY_MB:hardware.memory_mb"
    "VM_HARDWARE_CPU_COUNT:hardware.cpu_count"
    "VM_HARDWARE_VRAM_MB:hardware.vram_mb"
    "VM_HARDWARE_DISK_SIZE_MB:hardware.disk_size_mb"
    "VM_HARDWARE_DISK_FORMAT:hardware.disk_format"
    "VM_HARDWARE_GRAPHICS_CONTROLLER:hardware.graphics_controller"
    "VM_HARDWARE_FIRMWARE:hardware.firmware"
    "VM_HARDWARE_CHIPSET:hardware.chipset"
    "VM_DEVICES_AUDIO:devices.audio"
    "VM_DEVICES_USB:devices.usb"
    "VM_DEVICES_USB_CONTROLLER:devices.usb_controller"
    "VM_DEVICES_CLIPBOARD:devices.clipboard"
    "VM_DEVICES_DRAG_AND_DROP:devices.drag_and_drop"
    "VM_DEVICES_STORAGE_CONTROLLER_NAME:devices.storage_controller.name"
    "VM_DEVICES_STORAGE_CONTROLLER_TYPE:devices.storage_controller.type"
    "VM_DEVICES_STORAGE_CONTROLLER_CONTROLLER:devices.storage_controller.controller"
    "VM_UNATTENDED_INSTALL_USERNAME:unattended_install.username"
    "VM_UNATTENDED_INSTALL_PASSWORD_ENV:unattended_install.password_env"
    "VM_UNATTENDED_INSTALL_FULL_NAME:unattended_install.full_name"
    "VM_UNATTENDED_INSTALL_HOSTNAME:unattended_install.hostname"
    "VM_UNATTENDED_INSTALL_LOCALE:unattended_install.locale"
    "VM_UNATTENDED_INSTALL_TIME_ZONE:unattended_install.time_zone"
    "VM_STARTUP_TYPE:startup.type"
)
for required_entry in "${REQUIRED_CONFIG_VALUES[@]}"; do
    require_config_value "${required_entry%%:*}" "${required_entry#*:}"
done

VM_AUTOSTART="${VM_AUTOSTART:-false}"
VM_AUTOSTART_DELAY_SECONDS="${VM_AUTOSTART_DELAY_SECONDS:-0}"
VM_HARDWARE_SECURE_BOOT="${VM_HARDWARE_SECURE_BOOT:-false}"
VM_UNATTENDED_INSTALL_INSTALL_GUEST_ADDITIONS="${VM_UNATTENDED_INSTALL_INSTALL_GUEST_ADDITIONS:-true}"
VM_NETWORK_ADAPTERS_COUNT="${VM_NETWORK_ADAPTERS_COUNT:-0}"
VM_BOOT_ORDER_COUNT="${VM_BOOT_ORDER_COUNT:-0}"

require_boolean "$VM_AUTOSTART" autostart
require_boolean "$VM_HARDWARE_SECURE_BOOT" hardware.secure_boot
require_boolean "$VM_DEVICES_USB" devices.usb
require_boolean "$VM_UNATTENDED_INSTALL_INSTALL_GUEST_ADDITIONS" unattended_install.install_guest_additions
require_non_negative_integer "$VM_AUTOSTART_DELAY_SECONDS" autostart_delay_seconds
require_positive_integer "$VM_HARDWARE_MEMORY_MB" hardware.memory_mb
require_positive_integer "$VM_HARDWARE_CPU_COUNT" hardware.cpu_count
require_positive_integer "$VM_HARDWARE_VRAM_MB" hardware.vram_mb
require_positive_integer "$VM_HARDWARE_DISK_SIZE_MB" hardware.disk_size_mb
require_non_negative_integer "$VM_NETWORK_ADAPTERS_COUNT" network_adapters
require_non_negative_integer "$VM_BOOT_ORDER_COUNT" boot_order

if [ "$VM_BOOT_ORDER_COUNT" -lt 1 ] || [ "$VM_BOOT_ORDER_COUNT" -gt 4 ]; then
    echo "ERROR: boot_order must contain between one and four entries." >&2
    exit 1
fi

declare -A USED_NETWORK_SLOTS=()
for ((adapter_index=0; adapter_index<VM_NETWORK_ADAPTERS_COUNT; adapter_index++)); do
    slot_variable="VM_NETWORK_ADAPTERS_${adapter_index}_SLOT"
    mode_variable="VM_NETWORK_ADAPTERS_${adapter_index}_MODE"
    require_config_value "$slot_variable" "network_adapters[$adapter_index].slot"
    require_config_value "$mode_variable" "network_adapters[$adapter_index].mode"
    slot="${!slot_variable}"
    mode="${!mode_variable}"
    require_positive_integer "$slot" "network_adapters[$adapter_index].slot"
    if [ "$slot" -gt 8 ]; then
        echo "ERROR: network_adapters[$adapter_index].slot must be between 1 and 8." >&2
        exit 1
    fi
    if [ -n "${USED_NETWORK_SLOTS[$slot]:-}" ]; then
        echo "ERROR: duplicate network adapter slot: $slot" >&2
        exit 1
    fi
    USED_NETWORK_SLOTS[$slot]=true

    case "$mode" in
        bridged)
            target_variable="VM_NETWORK_ADAPTERS_${adapter_index}_BRIDGED_ADAPTER"
            require_config_value "$target_variable" "network_adapters[$adapter_index].bridged_adapter"
            ;;
        hostonly)
            target_variable="VM_NETWORK_ADAPTERS_${adapter_index}_HOST_ONLY_ADAPTER"
            require_config_value "$target_variable" "network_adapters[$adapter_index].host_only_adapter"
            ;;
        nat) ;;
        natnetwork)
            target_variable="VM_NETWORK_ADAPTERS_${adapter_index}_NAT_NETWORK"
            require_config_value "$target_variable" "network_adapters[$adapter_index].nat_network"
            ;;
        *)
            echo "ERROR: unsupported network mode '$mode' in network_adapters[$adapter_index]." >&2
            exit 1
            ;;
    esac
done

if [[ ! "$VM_UNATTENDED_INSTALL_PASSWORD_ENV" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    echo "ERROR: unattended_install.password_env is not a valid environment variable name." >&2
    exit 1
fi

# VirtualBox accepts locales in language_COUNTRY form (for example, en_US),
# while Linux configurations commonly include an encoding or modifier.
UNATTENDED_LOCALE="${VM_UNATTENDED_INSTALL_LOCALE%%.*}"
UNATTENDED_LOCALE="${UNATTENDED_LOCALE%%@*}"
if [[ ! "$UNATTENDED_LOCALE" =~ ^[a-z]{2}_[A-Z]{2}$ ]]; then
    echo "ERROR: unattended_install.locale must resolve to language_COUNTRY (for example, en_US)." >&2
    exit 1
fi

UNATTENDED_HOSTNAME="$VM_UNATTENDED_INSTALL_HOSTNAME"
if [ "${#UNATTENDED_HOSTNAME}" -gt 253 ] ||
   [[ ! "$UNATTENDED_HOSTNAME" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$ ]]; then
    echo "ERROR: unattended_install.hostname must be a fully qualified domain name (for example, ubuntu2204-01.local)." >&2
    exit 1
fi

INSTALL_PASSWORD="${!VM_UNATTENDED_INSTALL_PASSWORD_ENV:-}"
if [ -z "$INSTALL_PASSWORD" ]; then
    echo "ERROR: set $VM_UNATTENDED_INSTALL_PASSWORD_ENV before running this command." >&2
    exit 1
fi

UBUNTU_ISO="$(expand_home_path "$VM_ISO_PATH")"
VM_BASE_FOLDER="$(expand_home_path "$VM_BASE_FOLDER")"
if [ ! -f "$UBUNTU_ISO" ]; then
    echo "ERROR: Ubuntu ISO not found: $UBUNTU_ISO" >&2
    exit 1
fi

command -v VBoxManage >/dev/null 2>&1 || { echo "ERROR: VBoxManage not found. Install VirtualBox first." >&2; exit 1; }

echo "[+] Detecting the operating system on the Ubuntu ISO"
if DETECTION_OUTPUT="$(VBoxManage unattended detect --iso="$UBUNTU_ISO" --machine-readable 2>&1)"; then
    :
elif [[ "$DETECTION_OUTPUT" == *"NS_ERROR_NOT_IMPLEMENTED"* ]]; then
    echo "WARNING: this VirtualBox build does not implement unattended ISO detection; continuing with unattended installation." >&2
else
    printf '%s\n' "$DETECTION_OUTPUT" >&2
    echo "ERROR: VirtualBox could not detect a supported unattended installation on: $UBUNTU_ISO" >&2
    exit 1
fi

if VBoxManage showvminfo "$VM_NAME" >/dev/null 2>&1; then
    echo "ERROR: VM already exists: $VM_NAME" >&2
    exit 1
fi

BOOT_1="${VM_BOOT_ORDER_0:-none}"
BOOT_2="${VM_BOOT_ORDER_1:-none}"
BOOT_3="${VM_BOOT_ORDER_2:-none}"
BOOT_4="${VM_BOOT_ORDER_3:-none}"
USB=off
if [ "$VM_DEVICES_USB" = "true" ]; then USB=on; fi
USB_XHCI=off
if [ "$VM_DEVICES_USB_CONTROLLER" = "usbxhci" ]; then USB_XHCI=on; fi
VBOX_AUTOSTART=off
if [ "$VM_AUTOSTART" = "true" ]; then VBOX_AUTOSTART=on; fi
SECURE_BOOT=off
if [ "$VM_HARDWARE_SECURE_BOOT" = "true" ]; then SECURE_BOOT=on; fi

echo "[+] Creating Ubuntu VM: $VM_NAME"
VBoxManage createvm \
    --name "$VM_NAME" \
    --ostype "$VM_OS_TYPE" \
    --basefolder "$VM_BASE_FOLDER" \
    --register

VBoxManage modifyvm "$VM_NAME" \
    --memory "$VM_HARDWARE_MEMORY_MB" \
    --cpus "$VM_HARDWARE_CPU_COUNT" \
    --vram "$VM_HARDWARE_VRAM_MB" \
    --graphicscontroller "$VM_HARDWARE_GRAPHICS_CONTROLLER" \
    --firmware "$VM_HARDWARE_FIRMWARE" \
    --chipset "$VM_HARDWARE_CHIPSET" \
    --ioapic on \
    --pae on \
    --boot1 "$BOOT_1" \
    --boot2 "$BOOT_2" \
    --boot3 "$BOOT_3" \
    --boot4 "$BOOT_4" \
    --audio-driver "$VM_DEVICES_AUDIO" \
    --usb "$USB" \
    --usbxhci "$USB_XHCI" \
    --clipboard "$VM_DEVICES_CLIPBOARD" \
    --draganddrop "$VM_DEVICES_DRAG_AND_DROP" \
    --autostart-enabled "$VBOX_AUTOSTART" \
    --autostart-delay "$VM_AUTOSTART_DELAY_SECONDS"

VBoxManage modifyvm "$VM_NAME" --secureboot "$SECURE_BOOT" 2>/dev/null || true

for ((adapter_index=0; adapter_index<VM_NETWORK_ADAPTERS_COUNT; adapter_index++)); do
    slot_variable="VM_NETWORK_ADAPTERS_${adapter_index}_SLOT"
    mode_variable="VM_NETWORK_ADAPTERS_${adapter_index}_MODE"
    slot="${!slot_variable}"
    mode="${!mode_variable}"
    case "$mode" in
        bridged)
            target_variable="VM_NETWORK_ADAPTERS_${adapter_index}_BRIDGED_ADAPTER"
            VBoxManage modifyvm "$VM_NAME" "--nic$slot" bridged \
                "--bridgeadapter$slot" "${!target_variable}"
            ;;
        hostonly)
            target_variable="VM_NETWORK_ADAPTERS_${adapter_index}_HOST_ONLY_ADAPTER"
            VBoxManage modifyvm "$VM_NAME" "--nic$slot" hostonly \
                "--hostonlyadapter$slot" "${!target_variable}"
            ;;
        nat)
            VBoxManage modifyvm "$VM_NAME" "--nic$slot" nat
            ;;
        natnetwork)
            target_variable="VM_NETWORK_ADAPTERS_${adapter_index}_NAT_NETWORK"
            VBoxManage modifyvm "$VM_NAME" "--nic$slot" natnetwork \
                "--nat-network$slot" "${!target_variable}"
            ;;
    esac
done

VM_DIR="$VM_BASE_FOLDER/$VM_NAME"
DISK_PATH="$VM_DIR/$VM_NAME.vdi"
echo "[+] Creating disk: $DISK_PATH"
VBoxManage createmedium disk \
    --filename "$DISK_PATH" \
    --size "$VM_HARDWARE_DISK_SIZE_MB" \
    --format "$VM_HARDWARE_DISK_FORMAT"

VBoxManage storagectl "$VM_NAME" \
    --name "$VM_DEVICES_STORAGE_CONTROLLER_NAME" \
    --add "$VM_DEVICES_STORAGE_CONTROLLER_TYPE" \
    --controller "$VM_DEVICES_STORAGE_CONTROLLER_CONTROLLER"

VBoxManage storageattach "$VM_NAME" \
    --storagectl "$VM_DEVICES_STORAGE_CONTROLLER_NAME" \
    --port 0 --device 0 --type hdd --medium "$DISK_PATH"

echo "[+] Configuring unattended Ubuntu installation"
UNATTENDED_ARGS=(
    unattended install "$VM_NAME"
    "--iso=$UBUNTU_ISO"
    "--user=$VM_UNATTENDED_INSTALL_USERNAME"
    "--password=$INSTALL_PASSWORD"
    "--full-user-name=$VM_UNATTENDED_INSTALL_FULL_NAME"
    "--locale=$UNATTENDED_LOCALE"
    "--country=${VM_UNATTENDED_INSTALL_COUNTRY:-US}"
    "--time-zone=$VM_UNATTENDED_INSTALL_TIME_ZONE"
    "--hostname=$UNATTENDED_HOSTNAME"
    "--start-vm=$VM_STARTUP_TYPE"
)
if [ "$VM_UNATTENDED_INSTALL_INSTALL_GUEST_ADDITIONS" = "true" ]; then
    UNATTENDED_ARGS+=(--install-additions)
fi
VBoxManage "${UNATTENDED_ARGS[@]}"

echo "[+] Ubuntu unattended installation started: $VM_NAME"
echo "[+] Disk: $DISK_PATH"
echo "[+] ISO:  $UBUNTU_ISO"
