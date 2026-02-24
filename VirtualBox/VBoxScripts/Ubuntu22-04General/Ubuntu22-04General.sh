#!/usr/bin/env bash
set -euo pipefail

VM_NAME="Ubuntu22.04-01"
ISO_PATH="/media/omer/Expansion/OS/ubuntu-20.04.2.0-desktop-amd64.iso"   # <-- change this
DISK_GB=80
RAM_MB=4048
CPUS=4

# Networking: choose ONE
NET_MODE="bridged"         # nat | bridged
BRIDGE_IF="wirednetwork"      # used only if NET_MODE="bridged"

# ---- checks ----
command -v VBoxManage >/dev/null 2>&1 || { echo "VBoxManage not found. Install VirtualBox."; exit 1; }
[[ -f "$ISO_PATH" ]] || { echo "ISO not found: $ISO_PATH"; exit 1; }

# ---- create VM ----
VBoxManage createvm --name "$VM_NAME" --ostype "Ubuntu22_LTS_64" --register

# Hardware config
VBoxManage modifyvm "$VM_NAME" \
  --memory "$RAM_MB" \
  --cpus "$CPUS" \
  --vram 128 \
  --ioapic on \
  --pae on \
  --chipset ich9 \
  --graphicscontroller vmsvga \
  --accelerate3d on \
  --boot1 dvd --boot2 disk \
  --usb on \
  --usbxhci on

# Windows 11 requirements: EFI + TPM 2.0
VBoxManage modifyvm "$VM_NAME" --firmware efi
# VBoxManage modifyvm "$VM_NAME" --tpm-type 2.0

# Try enabling Secure Boot (may vary by VirtualBox build; ignore if it fails)
# VBoxManage setextradata "$VM_NAME" "VBoxInternal/Devices/efi/0/Config/SecureBoot" "1" 2>/dev/null || true

# Networking
if [[ "$NET_MODE" == "nat" ]]; then
  VBoxManage modifyvm "$VM_NAME" --nic1 nat
elif [[ "$NET_MODE" == "bridged" ]]; then
  VBoxManage modifyvm "$VM_NAME" --nic1 bridged --bridgeadapter1 "$BRIDGE_IF"
else
  echo "Invalid NET_MODE: $NET_MODE (use nat or bridged)"
  exit 1
fi

# Storage: SATA controller + disk + ISO
VBoxManage storagectl "$VM_NAME" --name "SATA" --add sata --controller IntelAhci

# Create disk in default machine folder
DISK_PATH="$(VBoxManage showvminfo "$VM_NAME" --machinereadable | awk -F= '/^CfgFile=/{gsub(/"/,"",$2); print $2}' | sed 's/\.vbox$//')/${VM_NAME}.vdi"
VBoxManage createmedium disk --filename "$DISK_PATH" --size "$((DISK_GB * 1024))" --format VDI

VBoxManage storageattach "$VM_NAME" --storagectl "SATA" --port 0 --device 0 --type hdd --medium "$DISK_PATH"
VBoxManage storageattach "$VM_NAME" --storagectl "SATA" --port 1 --device 0 --type dvddrive --medium "$ISO_PATH"

# Start VM (GUI). Use headless if you prefer.
VBoxManage startvm "$VM_NAME" --type gui

echo "Created and started: $VM_NAME"
echo "Disk: $DISK_PATH"
echo "ISO:  $ISO_PATH"
