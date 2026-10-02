#!/usr/bin/env python3
"""Create win10-auto.local in VirtualBox, then configure it with Ansible."""

from __future__ import annotations

import argparse
import ipaddress
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

import yaml


SCRIPT_DIR = Path(__file__).resolve().parent
VBOX_SCRIPTS_DIR = SCRIPT_DIR.parent
DEFAULT_CONFIG = VBOX_SCRIPTS_DIR / "config/machines/win10-auto.local.yaml"
ANSIBLE_DIR = VBOX_SCRIPTS_DIR / "ansible"
INVENTORY_FILE = ANSIBLE_DIR / "inventory/generated-win10-auto.local.yaml"


def fail(message: str) -> None:
    print(f"ERROR: {message}", file=sys.stderr)
    raise SystemExit(1)


def command(*args: str, capture: bool = False) -> str:
    print("+", " ".join(args))
    result = subprocess.run(args, check=False, text=True, capture_output=capture)
    if result.returncode:
        if result.stderr:
            print(result.stderr, file=sys.stderr, end="")
        fail(f"command failed with exit code {result.returncode}")
    return result.stdout if capture else ""


def vbox(*args: str, capture: bool = False) -> str:
    return command("VBoxManage", *args, capture=capture)


def vm_exists(name: str) -> bool:
    return subprocess.run(
        ["VBoxManage", "showvminfo", name], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
    ).returncode == 0


def autostart_database_is_configured() -> bool:
    output = vbox("getproperty", "autostartdbpath", capture=True)
    _, separator, value = output.partition(":")
    return bool(separator and value.strip() and "not set" not in value.lower() and "no value" not in value.lower())


def vm_state(name: str) -> str:
    output = vbox("showvminfo", name, "--machinereadable", capture=True)
    for line in output.splitlines():
        if line.startswith("VMState="):
            return line.split("=", 1)[1].strip('"')
    return "unknown"


def wait_for_guestcontrol(name: str, username: str, password: str, retries: int, interval: int) -> None:
    for attempt in range(1, retries + 1):
        print(f"Waiting for VBox guest control ({attempt}/{retries}); VM state: {vm_state(name)}")
        result = subprocess.run(
            [
                "VBoxManage", "guestcontrol", name, "run", "--username", username, "--password", password,
                "--exe", r"C:\Windows\System32\cmd.exe", "--", "/c", "echo", "OK",
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        if result.returncode == 0:
            return
        time.sleep(interval)
    fail("VBox Guest Additions/guest control did not become available")


def install_openssh(name: str, username: str, password: str) -> None:
    powershell = r"""
$ErrorActionPreference = 'Stop'
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
Set-Service -Name sshd -StartupType Automatic
Start-Service -Name sshd
if (-not (Get-NetFirewallRule -Name OpenSSH-Server-In-TCP -ErrorAction SilentlyContinue)) {
  New-NetFirewallRule -Name OpenSSH-Server-In-TCP -DisplayName 'OpenSSH Server (sshd)' -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22
}
New-Item -Path 'HKLM:\SOFTWARE\OpenSSH' -Force | Out-Null
New-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -Value 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' -PropertyType String -Force | Out-Null
""".strip().replace("\n", "; ")
    vbox(
        "guestcontrol", name, "run", "--username", username, "--password", password,
        "--exe", r"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe", "--",
        "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", powershell,
    )


def guest_ip(name: str, property_name: str, retries: int = 60, interval: int = 5) -> str:
    for _ in range(retries):
        result = subprocess.run(
            ["VBoxManage", "guestproperty", "get", name, property_name],
            text=True,
            capture_output=True,
            check=False,
        )
        value = result.stdout.removeprefix("Value:").strip()
        try:
            return str(ipaddress.ip_address(value))
        except ValueError:
            time.sleep(interval)
    fail(f"no valid guest IP was published at {property_name}")


def write_inventory(config: dict, host: str) -> None:
    unattended = config["unattended_install"]
    inventory = {
        "all": {
            "children": {
                "windows": {
                    "hosts": {
                        config["name"]: {
                            "ansible_host": host,
                            "ansible_connection": "ssh",
                            "ansible_shell_type": "powershell",
                            "ansible_user": unattended["username"],
                            "ansible_password": "{{ lookup('ansible.builtin.env', 'WIN10_VM_PASSWORD') }}",
                            "windows_apps": config.get("apps", []),
                            "software_client": config.get("software_client", {}),
                        }
                    }
                }
            }
        }
    }
    INVENTORY_FILE.parent.mkdir(parents=True, exist_ok=True)
    INVENTORY_FILE.write_text(yaml.safe_dump(inventory, sort_keys=False), encoding="utf-8")
    print(f"Wrote Ansible inventory: {INVENTORY_FILE}")


def create_vm(config: dict, password: str) -> None:
    name = config["name"]
    unattended = config["unattended_install"]
    hardware = config["hardware"]
    devices = config["devices"]
    iso_path = Path(os.path.expandvars(os.path.expanduser(config["iso_path"])))
    base_folder = Path(os.path.expandvars(os.path.expanduser(config["base_folder"])))

    if not iso_path.is_file():
        fail(f"Windows ISO not found: {iso_path}")
    if vm_exists(name):
        fail(f"VM already exists: {name}. Refusing to modify an existing VM.")

    vbox("createvm", "--name", name, "--ostype", "Windows10_64", "--basefolder", str(base_folder), "--register")
    vbox(
        "modifyvm", name,
        "--memory", str(hardware["memory_mb"]), "--cpus", str(hardware["cpu_count"]),
        "--vram", str(hardware["vram_mb"]), "--graphicscontroller", hardware["graphics_controller"],
        "--firmware", hardware["firmware"], "--boot1", config["boot_order"][0],
        "--boot2", config["boot_order"][1], "--boot3", config["boot_order"][2], "--boot4", config["boot_order"][3],
        "--audio", devices["audio"], "--usb", "on" if devices["usb"] else "off",
        "--usbxhci", "on" if devices["usb_controller"] == "usbxhci" else "off",
        "--clipboard", devices["clipboard"], "--draganddrop", devices["drag_and_drop"],
        "--autostart-enabled", "on" if config["autostart"] else "off",
        "--autostart-delay", str(config["autostart_delay_seconds"]),
    )
    for setting, value in (("--tpm-type", hardware["tpm_type"]), ("--secureboot", "on" if hardware["secure_boot"] else "off")):
        subprocess.run(["VBoxManage", "modifyvm", name, setting, value], check=False)

    for adapter in config["network_adapters"]:
        slot, mode = str(adapter["slot"]), adapter["mode"]
        if mode == "bridged":
            vbox("modifyvm", name, f"--nic{slot}", "bridged", f"--bridgeadapter{slot}", adapter["bridged_adapter"])
        elif mode == "hostonly":
            vbox("modifyvm", name, f"--nic{slot}", "hostonly", f"--hostonlyadapter{slot}", adapter["host_only_adapter"])
        elif mode == "nat":
            vbox("modifyvm", name, f"--nic{slot}", "nat")
        elif mode == "natnetwork":
            vbox("modifyvm", name, f"--nic{slot}", "natnetwork", f"--nat-network{slot}", adapter["nat_network"])
        else:
            fail(f"unsupported NIC mode: {mode}")

    controller = devices["storage_controller"]
    disk_path = base_folder / name / f"{name}.vdi"
    vbox("createmedium", "disk", "--filename", str(disk_path), "--size", str(hardware["disk_size_mb"]), "--format", hardware["disk_format"])
    vbox("storagectl", name, "--name", controller["name"], "--add", controller["type"], "--controller", controller["controller"])
    vbox("storageattach", name, "--storagectl", controller["name"], "--port", "0", "--device", "0", "--type", "hdd", "--medium", str(disk_path))
    vbox("storageattach", name, "--storagectl", controller["name"], "--port", "1", "--device", "0", "--type", "dvddrive", "--medium", str(iso_path))
    vbox(
        "unattended", "install", name, "--iso", str(iso_path), "--image-index", str(unattended["image_index"]),
        "--user", unattended["username"], "--password", password, "--full-user-name", unattended["full_name"],
        "--install-additions", "--time-zone", unattended["time_zone"], "--locale", unattended["locale"],
        "--country", unattended["country"], "--hostname", unattended["hostname"],
        "--post-install-command", unattended["post_install_command"],
    )
    vbox("startvm", name, "--type", config["startup"]["type"])


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path, default=DEFAULT_CONFIG)
    parser.add_argument("--skip-ansible", action="store_true", help="create and bootstrap the VM only")
    args = parser.parse_args()

    if shutil.which("VBoxManage") is None:
        fail("VBoxManage is not installed or not on PATH")
    if not args.config.is_file():
        fail(f"configuration file not found: {args.config}")
    config = yaml.safe_load(args.config.read_text(encoding="utf-8"))
    password_env = config["unattended_install"]["password_env"]
    password = os.environ.get(password_env)
    if not password:
        fail(f"set {password_env} before running this command")
    if config["autostart"] and not autostart_database_is_configured():
        fail(
            "VBoxAutostart is enabled, but its host autostart database is not configured. "
            "Configure VBoxAutostart first (see README.md), or set autostart: false to provision without host-boot startup."
        )

    create_vm(config, password)
    startup = config["startup"]
    wait_for_guestcontrol(config["name"], config["unattended_install"]["username"], password, startup["guestcontrol_max_tries"], startup["guestcontrol_retry_seconds"])
    install_openssh(config["name"], config["unattended_install"]["username"], password)
    host = guest_ip(config["name"], config.get("ansible", {}).get("guest_ip_property", "/VirtualBox/GuestInfo/Net/0/V4/IP"))
    write_inventory(config, host)

    if not args.skip_ansible:
        if shutil.which("ansible-playbook") is None or shutil.which("ansible-galaxy") is None:
            fail("ansible-playbook and ansible-galaxy must be installed")
        if shutil.which("sshpass") is None:
            fail("sshpass is required for password-based Ansible SSH authentication")
        os.environ["ANSIBLE_CONFIG"] = str(ANSIBLE_DIR / "ansible.cfg")
        command("ansible-galaxy", "collection", "install", "-r", str(ANSIBLE_DIR / "requirements.yaml"))
        command("ansible-playbook", "-i", str(INVENTORY_FILE), str(ANSIBLE_DIR / "playbooks/win10.yaml"))


if __name__ == "__main__":
    main()
