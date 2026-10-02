#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
VBOX_SCRIPTS_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
CONFIG_FILE="${1:-$VBOX_SCRIPTS_DIR/config/machines/win10-auto.local.yaml}"
CONFIG_LOADER="$VBOX_SCRIPTS_DIR/tools/yaml_config_loader.py"

# ==============
# Runtime helpers
#===============

get_vm_state() {
    VBoxManage showvminfo "$VM_NAME" --machinereadable \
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
    local max_tries="$GUESTCONTROL_MAX_TRIES"
    local sleep_seconds="$GUESTCONTROL_RETRY_SECONDS"

    for ((i=1; i<=max_tries; i++)); do
        echo "[+] Waiting for guestcontrol/VBoxService... attempt $i/$max_tries"

        VM_STATE=$(get_vm_state)

        if [ "$VM_STATE" != "running" ]; then
            echo "[+] VM state is $VM_STATE"
            sleep "$sleep_seconds"
            continue
        fi

        if VBoxManage guestcontrol "$VM_NAME" run \
            --username "$WINDOWS_USER" \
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



# =========================
# Checks
# =========================

if [ "$#" -gt 1 ]; then
    echo "Usage: $0 [machine-config.yaml]" >&2
    exit 2
fi

command -v python3 >/dev/null 2>&1 || { echo "ERROR: python3 is required." >&2; exit 1; }
python3 -c 'import yaml' >/dev/null 2>&1 || { echo "ERROR: Python package PyYAML is required." >&2; exit 1; }
[ -f "$CONFIG_FILE" ] || { echo "ERROR: configuration file not found: $CONFIG_FILE" >&2; exit 1; }
[ -f "$CONFIG_LOADER" ] || { echo "ERROR: configuration loader not found: $CONFIG_LOADER" >&2; exit 1; }

CONFIG_VALUES_FILE="$(mktemp "${TMPDIR:-/tmp}/windows10-config.XXXXXX")"
cleanup_config_values() {
    rm -f -- "$CONFIG_VALUES_FILE"
}
trap cleanup_config_values EXIT

python3 "$CONFIG_LOADER" "$CONFIG_FILE" --format nul > "$CONFIG_VALUES_FILE"
while IFS= read -r -d '' config_key && IFS= read -r -d '' config_value; do
    if [[ ! "$config_key" =~ ^[A-Z][A-Z0-9_]*$ ]]; then
        echo "ERROR: parser returned an invalid variable name: $config_key" >&2
        exit 1
    fi
    printf -v "$config_key" '%s' "$config_value"
done < "$CONFIG_VALUES_FILE"

cleanup_config_values
trap - EXIT

VM_NAME="$NAME"
WINDOWS_ISO="$ISO_PATH"
VM_BASE_FOLDER="$BASE_FOLDER"
RAM_MB="$HARDWARE_MEMORY_MB"
CPU_COUNT="$HARDWARE_CPU_COUNT"
VRAM_MB="$HARDWARE_VRAM_MB"
DISK_SIZE_MB="$HARDWARE_DISK_SIZE_MB"
DISK_FORMAT="$HARDWARE_DISK_FORMAT"
GRAPHICS_CONTROLLER="$HARDWARE_GRAPHICS_CONTROLLER"
FIRMWARE="$HARDWARE_FIRMWARE"
TPM_TYPE="$HARDWARE_TPM_TYPE"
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
AUDIO="$DEVICES_AUDIO"
USB="off"
if [ "$DEVICES_USB" = "true" ]; then
    USB="on"
fi
USB_XHCI="off"
if [ "$DEVICES_USB_CONTROLLER" = "usbxhci" ]; then
    USB_XHCI="on"
fi
CLIPBOARD="$DEVICES_CLIPBOARD"
DRAG_AND_DROP="$DEVICES_DRAG_AND_DROP"
STORAGE_NAME="$DEVICES_STORAGE_CONTROLLER_NAME"
STORAGE_TYPE="$DEVICES_STORAGE_CONTROLLER_TYPE"
STORAGE_CONTROLLER="$DEVICES_STORAGE_CONTROLLER_CONTROLLER"
WINDOWS_USER="$UNATTENDED_INSTALL_USERNAME"
PASSWORD_ENV="$UNATTENDED_INSTALL_PASSWORD_ENV"
WINDOWS_FULL_NAME="$UNATTENDED_INSTALL_FULL_NAME"
IMAGE_INDEX="$UNATTENDED_INSTALL_IMAGE_INDEX"
INSTALL_GUEST_ADDITIONS="$UNATTENDED_INSTALL_INSTALL_GUEST_ADDITIONS"
TIME_ZONE="$UNATTENDED_INSTALL_TIME_ZONE"
LOCALE="$UNATTENDED_INSTALL_LOCALE"
COUNTRY="$UNATTENDED_INSTALL_COUNTRY"
GUEST_HOSTNAME="$UNATTENDED_INSTALL_HOSTNAME"
POST_INSTALL_COMMAND="$UNATTENDED_INSTALL_POST_INSTALL_COMMAND"
START_TYPE="$STARTUP_TYPE"
GUESTCONTROL_MAX_TRIES="$STARTUP_GUESTCONTROL_MAX_TRIES"
GUESTCONTROL_RETRY_SECONDS="$STARTUP_GUESTCONTROL_RETRY_SECONDS"
POST_INSTALL_WAIT_SECONDS="$STARTUP_POST_INSTALL_WAIT_SECONDS"
REBOOT_WAIT_SECONDS="$STARTUP_REBOOT_WAIT_SECONDS"
VM_STATE_MAX_TRIES="${STARTUP_VM_STATE_MAX_TRIES:-60}"
VM_STATE_RETRY_SECONDS="${STARTUP_VM_STATE_RETRY_SECONDS:-5}"
AUTOSTART_CONFIG="$AUTOSTART"
AUTOSTART="off"
if [ "$AUTOSTART_CONFIG" = "true" ]; then
    AUTOSTART="on"
fi
AUTOSTART_DELAY="$AUTOSTART_DELAY_SECONDS"

WINDOWS_ISO="$(expand_home_path "$WINDOWS_ISO")"
VM_BASE_FOLDER="$(expand_home_path "$VM_BASE_FOLDER")"
SOFTWARE_CLIENT_MSI="$SOFTWARE_CLIENT_INSTALLER"
if [[ "$SOFTWARE_CLIENT_MSI" != /* ]]; then
    SOFTWARE_CLIENT_MSI="$VBOX_SCRIPTS_DIR/$SOFTWARE_CLIENT_MSI"
fi
GUEST_INSTALLER_DIR="$SOFTWARE_CLIENT_GUEST_INSTALLER_DIR"
GUEST_SOFTWARE_CLIENT_MSI="${GUEST_INSTALLER_DIR}\\$(basename -- "$SOFTWARE_CLIENT_MSI")"
SOFTWARE_CLIENT_EXE="$SOFTWARE_CLIENT_EXECUTABLE"
SOFTWARE_CLIENT_SERVER_URL="${SOFTWARE_CLIENT_SERVER_URL:-}"

WINDOWS_PASSWORD="${!PASSWORD_ENV:-}"

[ -n "$WINDOWS_PASSWORD" ] || { echo "ERROR: set $PASSWORD_ENV before running this command." >&2; exit 1; }

if ! command -v VBoxManage >/dev/null 2>&1; then
    echo "ERROR: VBoxManage not found. Install VirtualBox first."
    exit 1
fi

if [ ! -f "$WINDOWS_ISO" ]; then
    echo "ERROR: Windows ISO not found: $WINDOWS_ISO"
    exit 1
fi

if [ ! -f "$SOFTWARE_CLIENT_MSI" ]; then
    echo "ERROR: SoftwareClient installer not found: $SOFTWARE_CLIENT_MSI"
    exit 1
fi

if VBoxManage showvminfo "$VM_NAME" >/dev/null 2>&1; then
    echo "ERROR: VM already exists: $VM_NAME"
    exit 1
fi

# =========================
# Create VM
# =========================

echo "[+] Creating VM: $VM_NAME"

VBoxManage createvm \
    --name "$VM_NAME" \
    --ostype "$OS_TYPE" \
    --basefolder "$VM_BASE_FOLDER" \
    --register

VBoxManage modifyvm "$VM_NAME" \
    --memory "$RAM_MB" \
    --cpus "$CPU_COUNT" \
    --vram "$VRAM_MB" \
    --graphicscontroller "$GRAPHICS_CONTROLLER" \
    --firmware "$FIRMWARE" \
    --boot1 "$BOOT_1" \
    --boot2 "$BOOT_2" \
    --boot3 "$BOOT_3" \
    --boot4 "$BOOT_4" \
    --audio "$AUDIO" \
    --usb "$USB" \
    --usbxhci "$USB_XHCI" \
    --clipboard "$CLIPBOARD" \
    --draganddrop "$DRAG_AND_DROP" \
    --autostart-enabled "$AUTOSTART" \
    --autostart-delay "$AUTOSTART_DELAY"

for ((adapter_index=0; adapter_index<NETWORK_ADAPTERS_COUNT; adapter_index++)); do
    slot_variable="NETWORK_ADAPTERS_${adapter_index}_SLOT"
    mode_variable="NETWORK_ADAPTERS_${adapter_index}_MODE"
    slot="${!slot_variable}"
    mode="${!mode_variable}"
    case "$mode" in
        bridged)
            target_variable="NETWORK_ADAPTERS_${adapter_index}_BRIDGED_ADAPTER"
            VBoxManage modifyvm "$VM_NAME" "--nic$slot" bridged \
                "--bridgeadapter$slot" "${!target_variable}"
            ;;
        hostonly)
            target_variable="NETWORK_ADAPTERS_${adapter_index}_HOST_ONLY_ADAPTER"
            VBoxManage modifyvm "$VM_NAME" "--nic$slot" hostonly \
                "--hostonlyadapter$slot" "${!target_variable}"
            ;;
        nat)
            VBoxManage modifyvm "$VM_NAME" "--nic$slot" nat
            ;;
        natnetwork)
            target_variable="NETWORK_ADAPTERS_${adapter_index}_NAT_NETWORK"
            VBoxManage modifyvm "$VM_NAME" "--nic$slot" natnetwork \
                "--nat-network$slot" "${!target_variable}"
            ;;
        *)
            echo "ERROR: unsupported network mode '$mode' in adapter slot $slot." >&2
            exit 1
            ;;
    esac
done

# Fallbacks for modern configurations
VBoxManage modifyvm "$VM_NAME" --tpm-type "$TPM_TYPE" 2>/dev/null || true
VBoxManage modifyvm "$VM_NAME" --secureboot "$SECURE_BOOT" 2>/dev/null || true

# =========================
# Create disk
# =========================

VM_DIR="$VM_BASE_FOLDER/$VM_NAME"
DISK_PATH="$VM_DIR/$VM_NAME.vdi"

echo "[+] Creating disk: $DISK_PATH"

VBoxManage createmedium disk \
    --filename "$DISK_PATH" \
    --size "$DISK_SIZE_MB" \
    --format "$DISK_FORMAT"

VBoxManage storagectl "$VM_NAME" \
    --name "$STORAGE_NAME" \
    --add "$STORAGE_TYPE" \
    --controller "$STORAGE_CONTROLLER"

VBoxManage storageattach "$VM_NAME" \
    --storagectl "$STORAGE_NAME" \
    --port 0 \
    --device 0 \
    --type hdd \
    --medium "$DISK_PATH"

VBoxManage storageattach "$VM_NAME" \
    --storagectl "$STORAGE_NAME" \
    --port 1 \
    --device 0 \
    --type dvddrive \
    --medium "$WINDOWS_ISO"

# =========================
# Unattended Windows install
# =========================

echo "[+] Configuring unattended Windows installation"

UNATTENDED_ARGS=(
    unattended install "$VM_NAME"
    "--iso=$WINDOWS_ISO"
    "--image-index=$IMAGE_INDEX"
    "--user=$WINDOWS_USER"
    "--password=$WINDOWS_PASSWORD"
    "--full-user-name=$WINDOWS_FULL_NAME"
    "--time-zone=$TIME_ZONE"
    "--locale=$LOCALE"
    "--country=$COUNTRY"
    "--hostname=$GUEST_HOSTNAME"
    "--post-install-command=$POST_INSTALL_COMMAND"
)
if [ "$INSTALL_GUEST_ADDITIONS" = "true" ]; then
    UNATTENDED_ARGS+=(--install-additions)
fi
VBoxManage "${UNATTENDED_ARGS[@]}"

# =========================
# Start VM
# =========================

echo "[+] Starting VM using VirtualBox frontend: $START_TYPE"
VBoxManage startvm "$VM_NAME" --type "$START_TYPE"

# Windows Setup's UEFI DVD bootloader waits briefly for "Press any key to boot
# from CD or DVD".  A headless VM has no physical keyboard, so accept that
# prompt explicitly.  0x39/0xb9 are the make/break scan codes for Space.
sleep 2
echo "[+] Accepting the Windows Setup DVD boot prompt..."
VBoxManage controlvm "$VM_NAME" keyboardputscancode 39 b9

echo "[+] Windows installation has started. This will take a while..."

# =========================
# Wait for Windows guestcontrol
# =========================

wait_for_guestcontrol

# Give Windows setup tasks time to finish before forcing a reboot.
echo "[+] Initial connection verified. Waiting for background setups to settle..."
sleep "$POST_INSTALL_WAIT_SECONDS"

echo "[+] Ejecting the Windows installation ISO..."
VBoxManage storageattach "$VM_NAME" \
    --storagectl "$STORAGE_NAME" \
    --port 1 \
    --device 0 \
    --medium emptydrive

echo "[+] Shutting down so the permanent disk-first boot order can be applied..."
VBoxManage guestcontrol "$VM_NAME" run \
  --username "$WINDOWS_USER" \
  --password "$WINDOWS_PASSWORD" \
  --exe "C:\\Windows\\System32\\shutdown.exe" \
  -- /s /t 5 /f || true

echo "[+] Waiting for the VM to power off..."
wait_for_vm_state poweroff

echo "[+] Switching to disk-first boot order..."
VBoxManage modifyvm "$VM_NAME" \
    --boot1 "$BOOT_2" \
    --boot2 "$BOOT_1" \
    --boot3 "$BOOT_3" \
    --boot4 "$BOOT_4"

echo "[+] Starting from the installed disk..."
VBoxManage startvm "$VM_NAME" --type "$START_TYPE"
sleep "$REBOOT_WAIT_SECONDS"
wait_for_guestcontrol

echo "[+] Copying SoftwareClient installer into Windows..."
VBoxManage guestcontrol "$VM_NAME" mkdir "$GUEST_INSTALLER_DIR" \
    --username "$WINDOWS_USER" \
    --password "$WINDOWS_PASSWORD" \
    --parents

VBoxManage guestcontrol "$VM_NAME" copyto \
    --username "$WINDOWS_USER" \
    --password "$WINDOWS_PASSWORD" \
    "$SOFTWARE_CLIENT_MSI" \
    "$GUEST_SOFTWARE_CLIENT_MSI"

echo "[+] Installing SoftwareClient..."
VBoxManage guestcontrol "$VM_NAME" run \
    --username "$WINDOWS_USER" \
    --password "$WINDOWS_PASSWORD" \
    --wait-stdout \
    --wait-stderr \
    --exe "C:\\Windows\\System32\\msiexec.exe" \
    -- /i "$GUEST_SOFTWARE_CLIENT_MSI" /qn /norestart

if [ -n "$SOFTWARE_CLIENT_SERVER_URL" ]; then
    echo "[+] Configuring SoftwareClient server: $SOFTWARE_CLIENT_SERVER_URL"
    VBoxManage guestcontrol "$VM_NAME" run \
        --username "$WINDOWS_USER" \
        --password "$WINDOWS_PASSWORD" \
        --wait-stdout \
        --wait-stderr \
        --exe "$SOFTWARE_CLIENT_EXE" \
        -- configure "$SOFTWARE_CLIENT_SERVER_URL"
fi

echo "[+] Done."
echo "[+] VM configuration fully processed: $VM_NAME"
