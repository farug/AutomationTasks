#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INVENTORY="$SCRIPT_DIR/ansible/inventory/generated-win10-auto.local.yaml"

if [[ ! -f "$INVENTORY" ]]; then
  echo "ERROR: inventory not found. Run ./run-win10-auto.sh --skip-ansible first." >&2
  exit 1
fi

command -v sshpass >/dev/null 2>&1 || { echo "ERROR: sshpass is required." >&2; exit 1; }
command -v ansible-playbook >/dev/null 2>&1 || { echo "ERROR: ansible-playbook is required." >&2; exit 1; }
command -v ansible-galaxy >/dev/null 2>&1 || { echo "ERROR: ansible-galaxy is required." >&2; exit 1; }
: "${WIN10_VM_PASSWORD:?ERROR: set WIN10_VM_PASSWORD before running this command}"

export ANSIBLE_CONFIG="$SCRIPT_DIR/ansible/ansible.cfg"
ansible-galaxy collection install -r "$SCRIPT_DIR/ansible/requirements.yaml"
ansible-playbook -i "$INVENTORY" "$SCRIPT_DIR/ansible/playbooks/win10.yaml"
