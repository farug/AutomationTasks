#!/usr/bin/env bash
set -euo pipefail

# =========================
# User configuration
# =========================

VM_NAME="win10-auto.local"
WINDOWS_ISO="/opt/ISOS/SW_DVD9_Win_Pro_10_21H2.4_64BIT_English_Pro_Ent_EDU_N_MLF_X23-08263.ISO"

VM_BASE_FOLDER="$HOME/VirtualBoxVMs"

RAM_MB=8192
CPU_COUNT=4
VRAM_MB=128
DISK_SIZE_MB=50000       # 50 GB

WINDOWS_USER="adminuser"
WINDOWS_PASSWORD="Password123!"
WINDOWS_FULL_NAME="Admin User"

# Ensure this index matches your exact ISO layout (typically 5 is Pro/Ent)
IMAGE_INDEX=5 
OS_TYPE="Windows10_64"

# Applications to install with Chocolatey
CHOCO_APPS=(
  "7zip"
  "googlechrome"
  "notepadplusplus"
  "git"
  "vscode"
  "forticlientvpn"
  "mobaxterm"
)



# ==============
# Functions
#===============

get_vm_state() {
    VBoxManage showvminfo "$VM_NAME" --machinereadable \
        | awk -F= '/^VMState=/{gsub(/"/, "", $2); print $2}'
}

wait_for_guestcontrol() {
    local max_tries=120
    local sleep_seconds=15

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


install_choco(){

echo "[+] Installing Chocolatey..."
VBoxManage guestcontrol "$VM_NAME" run \
    --username "$WINDOWS_USER" \
    --password "$WINDOWS_PASSWORD" \
    --exe "C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe" \
    -- powershell.exe -NoProfile -ExecutionPolicy Bypass -Command \
    "\"[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; iex ((New-Object System.Net.WebClient).DownloadString('https://community.chocolatey.org/install.ps1'))\""

}



# =========================
# Checks
# =========================

if ! command -v VBoxManage >/dev/null 2>&1; then
    echo "ERROR: VBoxManage not found. Install VirtualBox first."
    exit 1
fi

if [ ! -f "$WINDOWS_ISO" ]; then
    echo "ERROR: Windows ISO not found: $WINDOWS_ISO"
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
    --graphicscontroller vboxsvga \
    --firmware bios \
    --boot1 dvd \
    --boot2 disk \
    --boot3 none \
    --boot4 none \
    --nic1 nat \
    --audio none \
    --usb on \
    --usbxhci on \
    --clipboard bidirectional \
    --draganddrop bidirectional

# Fallbacks for modern configurations
VBoxManage modifyvm "$VM_NAME" --tpm-type 2.0 2>/dev/null || true
VBoxManage modifyvm "$VM_NAME" --secureboot on 2>/dev/null || true

# =========================
# Create disk
# =========================

VM_DIR="$VM_BASE_FOLDER/$VM_NAME"
DISK_PATH="$VM_DIR/$VM_NAME.vdi"

echo "[+] Creating disk: $DISK_PATH"

VBoxManage createmedium disk \
    --filename "$DISK_PATH" \
    --size "$DISK_SIZE_MB" \
    --format VDI

VBoxManage storagectl "$VM_NAME" \
    --name "SATA Controller" \
    --add sata \
    --controller IntelAhci

VBoxManage storageattach "$VM_NAME" \
    --storagectl "SATA Controller" \
    --port 0 \
    --device 0 \
    --type hdd \
    --medium "$DISK_PATH"

VBoxManage storageattach "$VM_NAME" \
    --storagectl "SATA Controller" \
    --port 1 \
    --device 0 \
    --type dvddrive \
    --medium "$WINDOWS_ISO"

# =========================
# Unattended Windows install
# =========================

echo "[+] Configuring unattended Windows installation"

VBoxManage unattended install "$VM_NAME" \
    --iso="$WINDOWS_ISO" \
    --image-index="$IMAGE_INDEX" \
    --user="$WINDOWS_USER" \
    --password="$WINDOWS_PASSWORD" \
    --full-user-name="$WINDOWS_FULL_NAME" \
    --install-additions \
    --time-zone="Europe/Istanbul" \
    --locale="en_US" \
    --country="TR" \
    --hostname="win10-auto.local" \
    --post-install-command="powershell.exe -Command \"Set-ItemProperty -Path 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Policies\System' -Name 'EnableLUA' -Value 0; Start-Service VBoxService\""

# =========================
# Start VM
# =========================

echo "[+] Starting VM headlessly"
VBoxManage startvm "$VM_NAME" --type headless

echo "[+] Windows installation has started. This will take a while..."

# =========================
# Wait for Windows guestcontrol
# =========================

wait_for_guestcontrol

# Give Windows setup tasks an extra 60 seconds to breath before forcing a reboot
echo "[+] Initial connection verified. Waiting for background setups to settle..."
sleep 60

echo "[+] Rebooting to clean up any active Windows setup locks..."
VBoxManage guestcontrol "$VM_NAME" run \
  --username "$WINDOWS_USER" \
  --password "$WINDOWS_PASSWORD" \
  --exe "C:\\Windows\\System32\\shutdown.exe" \
  -- /r /t 5 /f || true

echo "[+] Waiting for machine to cycle back up..."
sleep 45
wait_for_guestcontrol

# Install Winget package dependencies
install_choco

# =========================
# Install applications (Chocolatey)
# =========================

echo "[+] Executing application installations with Chocolatey..."

for APP in "${CHOCO_APPS[@]}"; do
    echo "[+] Installing: $APP";
    
    VBoxManage guestcontrol "$VM_NAME" run \
        --username "$WINDOWS_USER" \
        --password "$WINDOWS_PASSWORD" \
        --exe "C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe" \
        -- powershell.exe -NoProfile -ExecutionPolicy Bypass -Command \
        "\"try { choco install $APP -y --no-progress; if (\$LASTEXITCODE -ne 0 -and \$LASTEXITCODE -ne 1641 -and \$LASTEXITCODE -ne 3010) { exit 1 } } catch { exit 1 }\"" \
        || echo "[!] Failed to install $APP"
done

echo "[+] Done."
echo "[+] VM configuration fully processed: $VM_NAME"
