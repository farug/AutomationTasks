#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
VBOX_SCRIPTS_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
MACHINES_DIR="$VBOX_SCRIPTS_DIR/config/machines"
CONFIG_LOADER="$VBOX_SCRIPTS_DIR/tools/yaml_config_loader.py"

# ==============
# Runtime helpers
#===============

get_vm_state() {
    VBoxManage showvminfo "$NAME" --machinereadable \
        | awk -F= '/^VMState=/{gsub(/"/, "", $2); print $2}'
}

wait_for_vm_state() {
    local expected_state="$1"
    local max_tries="$VM_STATE_MAX_TRIES"
    local sleep_seconds="$VM_STATE_RETRY_SECONDS"

    for ((i=1; i<=max_tries; i++)); do
        if [ "$(get_vm_state)" = "$expected_state" ]; then
            return 0
        fi
        sleep "$sleep_seconds"
    done

    echo "ERROR: VM did not reach state: $expected_state"
    return 1
}

wait_for_guestcontrol() {
    local max_tries="$STARTUP_GUESTCONTROL_MAX_TRIES"
    local sleep_seconds="$STARTUP_GUESTCONTROL_RETRY_SECONDS"

    for ((i=1; i<=max_tries; i++)); do
        echo "[+] Waiting for guestcontrol/VBoxService... attempt $i/$max_tries"

        VM_STATE=$(get_vm_state)

        if [ "$VM_STATE" != "running" ]; then
            echo "[+] VM state is $VM_STATE"
            sleep "$sleep_seconds"
            continue
        fi

        if VBoxManage guestcontrol "$NAME" run \
            --username "$UNATTENDED_INSTALL_USERNAME" \
            --password "$WINDOWS_PASSWORD" \
            --exe "C:\\Windows\\System32\\cmd.exe" \
            -- /c "echo OK" >/dev/null 2>&1; then

            echo "[+] guestcontrol is ready."
            return 0
        fi

        sleep "$sleep_seconds"
    done

    echo "ERROR: guestcontrol/VBoxService did not become ready."
    return 1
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



# =========================
# Checks
# =========================

if [ "$#" -ne 1 ]; then
    echo "Usage: $0 <machine-name>" >&2
    echo "Example: $0 win10-auto.local" >&2
    exit 2
fi

MACHINE_NAME="$1"
if [[ ! "$MACHINE_NAME" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    echo "ERROR: machine name may contain only letters, numbers, dots, underscores, and hyphens." >&2
    exit 2
fi

YAML_CONFIG="$MACHINES_DIR/windows.node.yaml"
YML_CONFIG="$MACHINES_DIR/windows.node.yml"
if [ -f "$YAML_CONFIG" ] && [ -f "$YML_CONFIG" ]; then
    echo "ERROR: both windows.node.yaml and windows.node.yml exist. Keep only one." >&2
    exit 1
elif [ -f "$YAML_CONFIG" ]; then
    CONFIG_FILE="$YAML_CONFIG"
elif [ -f "$YML_CONFIG" ]; then
    CONFIG_FILE="$YML_CONFIG"
else
    echo "ERROR: Windows machine catalog not found." >&2
    echo "Expected: $YAML_CONFIG (or $YML_CONFIG)" >&2
    exit 1
fi

command -v python3 >/dev/null 2>&1 || { echo "ERROR: python3 is required." >&2; exit 1; }
python3 -c 'import yaml' >/dev/null 2>&1 || { echo "ERROR: Python package PyYAML is required." >&2; exit 1; }
[ -f "$CONFIG_LOADER" ] || { echo "ERROR: configuration loader not found: $CONFIG_LOADER" >&2; exit 1; }

CONFIG_VALUES_FILE="$(mktemp "${TMPDIR:-/tmp}/windows10-config.XXXXXX")"
cleanup_config_values() {
    rm -f -- "$CONFIG_VALUES_FILE"
}
trap cleanup_config_values EXIT

python3 "$CONFIG_LOADER" "$CONFIG_FILE" \
    --select machines \
    --select "$MACHINE_NAME" \
    --format nul > "$CONFIG_VALUES_FILE"
while IFS= read -r -d '' config_key && IFS= read -r -d '' config_value; do
    if [[ ! "$config_key" =~ ^[A-Z][A-Z0-9_]*$ ]]; then
        echo "ERROR: parser returned an invalid variable name: $config_key" >&2
        exit 1
    fi
    printf -v "$config_key" '%s' "$config_value"
done < "$CONFIG_VALUES_FILE"

cleanup_config_values
trap - EXIT

require_config_value "NAME" "name"
require_config_value "TYPE" "type"
if [ "$NAME" != "$MACHINE_NAME" ]; then
    echo "ERROR: requested machine '$MACHINE_NAME' does not match YAML name '$NAME'." >&2
    exit 1
fi
if [ "$TYPE" != "windows" ]; then
    echo "ERROR: $CONFIG_FILE is not a Windows machine configuration (type: $TYPE)." >&2
    exit 1
fi

REQUIRED_CONFIG_VALUES=(
    "OS_TYPE:os_type"
    "ISO_PATH:iso_path"
    "BASE_FOLDER:base_folder"
    "HARDWARE_MEMORY_MB:hardware.memory_mb"
    "HARDWARE_CPU_COUNT:hardware.cpu_count"
    "HARDWARE_VRAM_MB:hardware.vram_mb"
    "HARDWARE_DISK_SIZE_MB:hardware.disk_size_mb"
    "HARDWARE_DISK_FORMAT:hardware.disk_format"
    "HARDWARE_GRAPHICS_CONTROLLER:hardware.graphics_controller"
    "HARDWARE_FIRMWARE:hardware.firmware"
    "DEVICES_AUDIO:devices.audio"
    "DEVICES_USB:devices.usb"
    "DEVICES_USB_CONTROLLER:devices.usb_controller"
    "DEVICES_CLIPBOARD:devices.clipboard"
    "DEVICES_DRAG_AND_DROP:devices.drag_and_drop"
    "DEVICES_STORAGE_CONTROLLER_NAME:devices.storage_controller.name"
    "DEVICES_STORAGE_CONTROLLER_TYPE:devices.storage_controller.type"
    "DEVICES_STORAGE_CONTROLLER_CONTROLLER:devices.storage_controller.controller"
    "UNATTENDED_INSTALL_IMAGE_INDEX:unattended_install.image_index"
    "UNATTENDED_INSTALL_USERNAME:unattended_install.username"
    "UNATTENDED_INSTALL_PASSWORD_ENV:unattended_install.password_env"
    "UNATTENDED_INSTALL_FULL_NAME:unattended_install.full_name"
    "UNATTENDED_INSTALL_TIME_ZONE:unattended_install.time_zone"
    "UNATTENDED_INSTALL_LOCALE:unattended_install.locale"
    "UNATTENDED_INSTALL_COUNTRY:unattended_install.country"
    "UNATTENDED_INSTALL_HOSTNAME:unattended_install.hostname"
    "STARTUP_TYPE:startup.type"
)
for required_entry in "${REQUIRED_CONFIG_VALUES[@]}"; do
    require_config_value "${required_entry%%:*}" "${required_entry#*:}"
done

if [[ ! "$UNATTENDED_INSTALL_PASSWORD_ENV" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    echo "ERROR: unattended_install.password_env is not a valid environment variable name." >&2
    exit 1
fi

require_positive_integer "$HARDWARE_MEMORY_MB" "hardware.memory_mb"
require_positive_integer "$HARDWARE_CPU_COUNT" "hardware.cpu_count"
require_positive_integer "$HARDWARE_VRAM_MB" "hardware.vram_mb"
require_positive_integer "$HARDWARE_DISK_SIZE_MB" "hardware.disk_size_mb"
require_non_negative_integer "${AUTOSTART_DELAY_SECONDS:-0}" "autostart_delay_seconds"

AUTOSTART="${AUTOSTART:-false}"
AUTOSTART_DELAY_SECONDS="${AUTOSTART_DELAY_SECONDS:-0}"
HARDWARE_TPM_TYPE="${HARDWARE_TPM_TYPE:-none}"
HARDWARE_SECURE_BOOT="${HARDWARE_SECURE_BOOT:-false}"
UNATTENDED_INSTALL_INSTALL_GUEST_ADDITIONS="${UNATTENDED_INSTALL_INSTALL_GUEST_ADDITIONS:-true}"
UNATTENDED_INSTALL_POST_INSTALL_COMMAND="${UNATTENDED_INSTALL_POST_INSTALL_COMMAND:-}"
STARTUP_GUESTCONTROL_MAX_TRIES="${STARTUP_GUESTCONTROL_MAX_TRIES:-120}"
STARTUP_GUESTCONTROL_RETRY_SECONDS="${STARTUP_GUESTCONTROL_RETRY_SECONDS:-15}"
STARTUP_POST_INSTALL_WAIT_SECONDS="${STARTUP_POST_INSTALL_WAIT_SECONDS:-60}"
STARTUP_REBOOT_WAIT_SECONDS="${STARTUP_REBOOT_WAIT_SECONDS:-45}"
NETWORK_ADAPTERS_COUNT="${NETWORK_ADAPTERS_COUNT:-0}"
BOOT_ORDER_COUNT="${BOOT_ORDER_COUNT:-0}"

require_non_negative_integer "$NETWORK_ADAPTERS_COUNT" "network_adapters"
require_non_negative_integer "$BOOT_ORDER_COUNT" "boot_order"
require_positive_integer "$STARTUP_GUESTCONTROL_MAX_TRIES" "startup.guestcontrol_max_tries"
require_positive_integer "$STARTUP_GUESTCONTROL_RETRY_SECONDS" "startup.guestcontrol_retry_seconds"
require_non_negative_integer "$STARTUP_POST_INSTALL_WAIT_SECONDS" "startup.post_install_wait_seconds"
require_non_negative_integer "$STARTUP_REBOOT_WAIT_SECONDS" "startup.reboot_wait_seconds"

for ((adapter_index=0; adapter_index<NETWORK_ADAPTERS_COUNT; adapter_index++)); do
    slot_variable="NETWORK_ADAPTERS_${adapter_index}_SLOT"
    mode_variable="NETWORK_ADAPTERS_${adapter_index}_MODE"
    require_config_value "$slot_variable" "network_adapters[$adapter_index].slot"
    require_config_value "$mode_variable" "network_adapters[$adapter_index].mode"
    mode="${!mode_variable}"
    case "$mode" in
        bridged) target_suffix="BRIDGED_ADAPTER"; target_key="bridged_adapter" ;;
        hostonly) target_suffix="HOST_ONLY_ADAPTER"; target_key="host_only_adapter" ;;
        nat) continue ;;
        natnetwork) target_suffix="NAT_NETWORK"; target_key="nat_network" ;;
        *)
            echo "ERROR: unsupported network mode '$mode' in network_adapters[$adapter_index]." >&2
            exit 1
            ;;
    esac
    target_variable="NETWORK_ADAPTERS_${adapter_index}_${target_suffix}"
    require_config_value "$target_variable" "network_adapters[$adapter_index].$target_key"
done

WINDOWS_ISO="$ISO_PATH"
VM_BASE_FOLDER="$BASE_FOLDER"
SECURE_BOOT="off"
if [ "$HARDWARE_SECURE_BOOT" = "true" ]; then
    SECURE_BOOT="on"
fi
if [ "$BOOT_ORDER_COUNT" -lt 1 ] || [ "$BOOT_ORDER_COUNT" -gt 4 ]; then
    echo "ERROR: boot_order must contain between one and four entries." >&2
    exit 1
fi
BOOT_1="${BOOT_ORDER_0:-none}"
BOOT_2="${BOOT_ORDER_1:-none}"
BOOT_3="${BOOT_ORDER_2:-none}"
BOOT_4="${BOOT_ORDER_3:-none}"
USB="off"
if [ "$DEVICES_USB" = "true" ]; then
    USB="on"
fi
USB_XHCI="off"
if [ "$DEVICES_USB_CONTROLLER" = "usbxhci" ]; then
    USB_XHCI="on"
fi
VM_STATE_MAX_TRIES="${STARTUP_VM_STATE_MAX_TRIES:-60}"
VM_STATE_RETRY_SECONDS="${STARTUP_VM_STATE_RETRY_SECONDS:-5}"
VBOX_AUTOSTART="off"
if [ "$AUTOSTART" = "true" ]; then
    VBOX_AUTOSTART="on"
fi
WINDOWS_ISO="$(expand_home_path "$WINDOWS_ISO")"
VM_BASE_FOLDER="$(expand_home_path "$VM_BASE_FOLDER")"
SOFTWARE_CLIENT_MSI="${SOFTWARE_CLIENT_INSTALLER:-}"
SOFTWARE_CLIENT_ENABLED=false
if [ -n "$SOFTWARE_CLIENT_MSI" ]; then
    SOFTWARE_CLIENT_ENABLED=true
    require_config_value "SOFTWARE_CLIENT_GUEST_INSTALLER_DIR" "software_client.guest_installer_dir"
    require_config_value "SOFTWARE_CLIENT_EXECUTABLE" "software_client.executable"
    if [[ "$SOFTWARE_CLIENT_MSI" != /* ]]; then
        SOFTWARE_CLIENT_MSI="$VBOX_SCRIPTS_DIR/$SOFTWARE_CLIENT_MSI"
    fi
    GUEST_SOFTWARE_CLIENT_MSI="${SOFTWARE_CLIENT_GUEST_INSTALLER_DIR}\\$(basename -- "$SOFTWARE_CLIENT_MSI")"
fi
SOFTWARE_CLIENT_SERVER_URL="${SOFTWARE_CLIENT_SERVER_URL:-}"
APPS_COUNT="${APPS_COUNT:-0}"
if [[ ! "$APPS_COUNT" =~ ^[0-9]+$ ]]; then
    echo "ERROR: apps must be a YAML list." >&2
    exit 1
fi
WINDOWS_APPS=()
for ((app_index=0; app_index<APPS_COUNT; app_index++)); do
    app_variable="APPS_${app_index}"
    app_name="${!app_variable:-}"
    if [ -z "$app_name" ]; then
        echo "ERROR: apps[$app_index] must be a non-empty application name." >&2
        exit 1
    fi
    WINDOWS_APPS+=("$app_name")
done

if [ "${#WINDOWS_APPS[@]}" -gt 0 ] && [ "$SOFTWARE_CLIENT_ENABLED" != "true" ]; then
    echo "ERROR: apps requires a software_client configuration with an installer." >&2
    exit 1
fi

WINDOWS_PASSWORD="${!UNATTENDED_INSTALL_PASSWORD_ENV:-}"

[ -n "$WINDOWS_PASSWORD" ] || { echo "ERROR: set $UNATTENDED_INSTALL_PASSWORD_ENV before running this command." >&2; exit 1; }

if ! command -v VBoxManage >/dev/null 2>&1; then
    echo "ERROR: VBoxManage not found. Install VirtualBox first."
    exit 1
fi

if [ ! -f "$WINDOWS_ISO" ]; then
    echo "ERROR: Windows ISO not found: $WINDOWS_ISO"
    exit 1
fi

if [ "$SOFTWARE_CLIENT_ENABLED" = "true" ] && [ ! -f "$SOFTWARE_CLIENT_MSI" ]; then
    echo "ERROR: SoftwareClient installer not found: $SOFTWARE_CLIENT_MSI"
    exit 1
fi

if VBoxManage showvminfo "$NAME" >/dev/null 2>&1; then
    echo "ERROR: VM already exists: $NAME"
    exit 1
fi

# =========================
# Create VM
# =========================

echo "[+] Creating VM: $NAME"

VBoxManage createvm \
    --name "$NAME" \
    --ostype "$OS_TYPE" \
    --basefolder "$VM_BASE_FOLDER" \
    --register

VBoxManage modifyvm "$NAME" \
    --memory "$HARDWARE_MEMORY_MB" \
    --cpus "$HARDWARE_CPU_COUNT" \
    --vram "$HARDWARE_VRAM_MB" \
    --graphicscontroller "$HARDWARE_GRAPHICS_CONTROLLER" \
    --firmware "$HARDWARE_FIRMWARE" \
    --boot1 "$BOOT_1" \
    --boot2 "$BOOT_2" \
    --boot3 "$BOOT_3" \
    --boot4 "$BOOT_4" \
    --audio "$DEVICES_AUDIO" \
    --usb "$USB" \
    --usbxhci "$USB_XHCI" \
    --clipboard "$DEVICES_CLIPBOARD" \
    --draganddrop "$DEVICES_DRAG_AND_DROP" \
    --autostart-enabled "$VBOX_AUTOSTART" \
    --autostart-delay "$AUTOSTART_DELAY_SECONDS"

for ((adapter_index=0; adapter_index<NETWORK_ADAPTERS_COUNT; adapter_index++)); do
    slot_variable="NETWORK_ADAPTERS_${adapter_index}_SLOT"
    mode_variable="NETWORK_ADAPTERS_${adapter_index}_MODE"
    slot="${!slot_variable}"
    mode="${!mode_variable}"
    case "$mode" in
        bridged)
            target_variable="NETWORK_ADAPTERS_${adapter_index}_BRIDGED_ADAPTER"
            VBoxManage modifyvm "$NAME" "--nic$slot" bridged \
                "--bridgeadapter$slot" "${!target_variable}"
            ;;
        hostonly)
            target_variable="NETWORK_ADAPTERS_${adapter_index}_HOST_ONLY_ADAPTER"
            VBoxManage modifyvm "$NAME" "--nic$slot" hostonly \
                "--hostonlyadapter$slot" "${!target_variable}"
            ;;
        nat)
            VBoxManage modifyvm "$NAME" "--nic$slot" nat
            ;;
        natnetwork)
            target_variable="NETWORK_ADAPTERS_${adapter_index}_NAT_NETWORK"
            VBoxManage modifyvm "$NAME" "--nic$slot" natnetwork \
                "--nat-network$slot" "${!target_variable}"
            ;;
        *)
            echo "ERROR: unsupported network mode '$mode' in adapter slot $slot." >&2
            exit 1
            ;;
    esac
done

# Fallbacks for modern configurations
VBoxManage modifyvm "$NAME" --tpm-type "$HARDWARE_TPM_TYPE" 2>/dev/null || true
VBoxManage modifyvm "$NAME" --secureboot "$SECURE_BOOT" 2>/dev/null || true

# =========================
# Create disk
# =========================

VM_DIR="$VM_BASE_FOLDER/$NAME"
DISK_PATH="$VM_DIR/$NAME.vdi"

echo "[+] Creating disk: $DISK_PATH"

VBoxManage createmedium disk \
    --filename "$DISK_PATH" \
    --size "$HARDWARE_DISK_SIZE_MB" \
    --format "$HARDWARE_DISK_FORMAT"

VBoxManage storagectl "$NAME" \
    --name "$DEVICES_STORAGE_CONTROLLER_NAME" \
    --add "$DEVICES_STORAGE_CONTROLLER_TYPE" \
    --controller "$DEVICES_STORAGE_CONTROLLER_CONTROLLER"

VBoxManage storageattach "$NAME" \
    --storagectl "$DEVICES_STORAGE_CONTROLLER_NAME" \
    --port 0 \
    --device 0 \
    --type hdd \
    --medium "$DISK_PATH"

VBoxManage storageattach "$NAME" \
    --storagectl "$DEVICES_STORAGE_CONTROLLER_NAME" \
    --port 1 \
    --device 0 \
    --type dvddrive \
    --medium "$WINDOWS_ISO"

# =========================
# Unattended Windows install
# =========================

echo "[+] Configuring unattended Windows installation"

UNATTENDED_ARGS=(
    unattended install "$NAME"
    "--iso=$WINDOWS_ISO"
    "--image-index=$UNATTENDED_INSTALL_IMAGE_INDEX"
    "--user=$UNATTENDED_INSTALL_USERNAME"
    "--password=$WINDOWS_PASSWORD"
    "--full-user-name=$UNATTENDED_INSTALL_FULL_NAME"
    "--time-zone=$UNATTENDED_INSTALL_TIME_ZONE"
    "--locale=$UNATTENDED_INSTALL_LOCALE"
    "--country=$UNATTENDED_INSTALL_COUNTRY"
    "--hostname=$UNATTENDED_INSTALL_HOSTNAME"
)
if [ "$UNATTENDED_INSTALL_INSTALL_GUEST_ADDITIONS" = "true" ]; then
    UNATTENDED_ARGS+=(--install-additions)
fi
if [ -n "$UNATTENDED_INSTALL_POST_INSTALL_COMMAND" ]; then
    UNATTENDED_ARGS+=("--post-install-command=$UNATTENDED_INSTALL_POST_INSTALL_COMMAND")
fi
VBoxManage "${UNATTENDED_ARGS[@]}"

# =========================
# Start VM
# =========================

echo "[+] Starting VM using VirtualBox frontend: $STARTUP_TYPE"
VBoxManage startvm "$NAME" --type "$STARTUP_TYPE"

# Windows Setup's UEFI DVD bootloader waits briefly for "Press any key to boot
# from CD or DVD".  A headless VM has no physical keyboard, so accept that
# prompt explicitly.  0x39/0xb9 are the make/break scan codes for Space.
sleep 2
echo "[+] Accepting the Windows Setup DVD boot prompt..."
VBoxManage controlvm "$NAME" keyboardputscancode 39 b9

echo "[+] Windows installation has started. This will take a while..."

# =========================
# Wait for Windows guestcontrol
# =========================

wait_for_guestcontrol

# Give Windows setup tasks time to finish before forcing a reboot.
echo "[+] Initial connection verified. Waiting for background setups to settle..."
sleep "$STARTUP_POST_INSTALL_WAIT_SECONDS"

echo "[+] Ejecting the Windows installation ISO..."
VBoxManage storageattach "$NAME" \
    --storagectl "$DEVICES_STORAGE_CONTROLLER_NAME" \
    --port 1 \
    --device 0 \
    --medium emptydrive

echo "[+] Shutting down so the permanent disk-first boot order can be applied..."
VBoxManage guestcontrol "$NAME" run \
  --username "$UNATTENDED_INSTALL_USERNAME" \
  --password "$WINDOWS_PASSWORD" \
  --exe "C:\\Windows\\System32\\shutdown.exe" \
  -- /s /t 5 /f || true

echo "[+] Waiting for the VM to power off..."
wait_for_vm_state poweroff

echo "[+] Switching to disk-first boot order..."
VBoxManage modifyvm "$NAME" \
    --boot1 "$BOOT_2" \
    --boot2 "$BOOT_1" \
    --boot3 "$BOOT_3" \
    --boot4 "$BOOT_4"

echo "[+] Starting from the installed disk..."
VBoxManage startvm "$NAME" --type "$STARTUP_TYPE"
sleep "$STARTUP_REBOOT_WAIT_SECONDS"
wait_for_guestcontrol

if [ "$SOFTWARE_CLIENT_ENABLED" = "true" ]; then
    echo "[+] Copying SoftwareClient installer into Windows..."
    VBoxManage guestcontrol "$NAME" mkdir "$SOFTWARE_CLIENT_GUEST_INSTALLER_DIR" \
        --username "$UNATTENDED_INSTALL_USERNAME" \
        --password "$WINDOWS_PASSWORD" \
        --parents

    VBoxManage guestcontrol "$NAME" copyto \
        --username "$UNATTENDED_INSTALL_USERNAME" \
        --password "$WINDOWS_PASSWORD" \
        "$SOFTWARE_CLIENT_MSI" \
        "$GUEST_SOFTWARE_CLIENT_MSI"

    echo "[+] Installing SoftwareClient..."
    VBoxManage guestcontrol "$NAME" run \
        --username "$UNATTENDED_INSTALL_USERNAME" \
        --password "$WINDOWS_PASSWORD" \
        --wait-stdout \
        --wait-stderr \
        --exe "C:\\Windows\\System32\\msiexec.exe" \
        -- /i "$GUEST_SOFTWARE_CLIENT_MSI" /qn /norestart

    if [ -n "$SOFTWARE_CLIENT_SERVER_URL" ]; then
        echo "[+] Configuring SoftwareClient server: $SOFTWARE_CLIENT_SERVER_URL"
        VBoxManage guestcontrol "$NAME" run \
            --username "$UNATTENDED_INSTALL_USERNAME" \
            --password "$WINDOWS_PASSWORD" \
            --wait-stdout \
            --wait-stderr \
            --exe "$SOFTWARE_CLIENT_EXECUTABLE" \
            -- configure "$SOFTWARE_CLIENT_SERVER_URL"
    fi
fi

if [ "${#WINDOWS_APPS[@]}" -gt 0 ]; then
    echo "[+] Installing configured applications with SoftwareClient..."
    for app_name in "${WINDOWS_APPS[@]}"; do
        echo "[+] Installing application: $app_name"
        if ! VBoxManage guestcontrol "$NAME" run \
            --username "$UNATTENDED_INSTALL_USERNAME" \
            --password "$WINDOWS_PASSWORD" \
            --wait-stdout \
            --wait-stderr \
            --exe "$SOFTWARE_CLIENT_EXECUTABLE" \
            -- install "$app_name" -y; then
            echo "WARNING: SoftwareClient failed to install application: $app_name. Continuing with the remaining applications." >&2
        fi
    done
fi

echo "[+] Done."
echo "[+] VM configuration fully processed: $NAME"
