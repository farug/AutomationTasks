@echo off
echo ========================================
echo [+] Starting Network and SSH Configuration
echo ========================================

:: Define Network Variables
set "ADAPTER_NAME=Ethernet"
set "IP_ADDRESS=192.168.1.50"
set "SUBNET=255.255.255.0"
set "GATEWAY=192.168.1.1"

echo [+] Configuring Static IP on %ADAPTER_NAME%...
netsh interface ip set address name="%ADAPTER_NAME%" static %IP_ADDRESS% %SUBNET% %GATEWAY%

echo [+] Installing OpenSSH Server...
:: Windows 10 includes OpenSSH as an optional feature. We use DISM to enable it.
dism /Online /Add-Capability /CapabilityName:OpenSSH.Server~~~~0.0.1.0

echo [+] Configuring SSH Service to Auto-Start...
sc config sshd start= auto

echo [+] Starting the SSH Service...
net start sshd

echo [+] Opening Port 22 in Windows Firewall...
netsh advfirewall firewall add rule name="OpenSSH-Server-In-TCP" dir=in action=allow protocol=TCP localport=22

echo ========================================
echo [+] Configuration Complete!
echo ========================================
exit /b 0