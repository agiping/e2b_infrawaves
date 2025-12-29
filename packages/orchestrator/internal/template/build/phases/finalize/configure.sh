#!/bin/bash
export BASH_XTRACEFD=1
set -euo pipefail

echo "Starting configuration script"

cat <<EOF > /.e2b
ENV_ID={{ .TemplateID }}
TEMPLATE_ID={{ .TemplateID }}
BUILD_ID={{ .BuildID }}
EOF

echo "Enable swap"
echo 0 > /proc/sys/vm/swappiness
swapon /swap/swapfile

# Create default user.
# if the /home/user directory exists, we copy the skeleton files to it because the adduser command
# will ignore the directory if it exists, but we want to include the skeleton files in the home directory
# in our case.
echo "Create default user 'user' (if doesn't exist yet)"
ADDUSER_OUTPUT=$(adduser -disabled-password --gecos "" user 2>&1 || true)
echo "$ADDUSER_OUTPUT"
if echo "$ADDUSER_OUTPUT" | grep -q "The home directory \`/home/user' already exists"; then
    # Copy skeleton files if they don't exist in the home directory
    echo "Copy skeleton files to /home/user"
    cp -rn /etc/skel/. /home/user/
fi

# Remove user from sudo group if they are in it (in case user already exists)
if groups user | grep -q '\bsudo\b'; then
    echo "Remove sudo from 'user'"
    # Use gpasswd or deluser depending on what's available
    gpasswd -d user sudo 2>/dev/null || deluser user sudo 2>/dev/null || true
fi

echo "Give 'user' ownership to /home/user"
mkdir -p /home/user
chown -R user:user /home/user

echo "Give 777 permission to /usr/local"
chmod 777 -R /usr/local

echo "Create /code directory"
mkdir -p /code
echo "Give 777 permission to /code"
chmod 777 -R /code

# Ensure /etc/resolv.conf is static (not managed by systemd-resolved)
# This is the final step, so we ensure it's correct before template is finalized
if [ -L /etc/resolv.conf ]; then
    echo "Removing symlink and creating static resolv.conf"
    rm -f /etc/resolv.conf
    cat > /etc/resolv.conf <<EOF
nameserver 8.8.8.8
nameserver 114.114.114.114
EOF
elif [ ! -f /etc/resolv.conf ] || ! grep -q "nameserver 8.8.8.8" /etc/resolv.conf 2>/dev/null; then
    echo "Creating/updating static resolv.conf"
    cat > /etc/resolv.conf <<EOF
nameserver 8.8.8.8
nameserver 114.114.114.114
EOF
fi

# Ensure systemd-resolved won't manage resolv.conf
if [ -f /etc/systemd/resolved.conf ]; then
    if ! grep -q "^DNSStubListener=no" /etc/systemd/resolved.conf; then
        if grep -q "^\[Resolve\]" /etc/systemd/resolved.conf; then
            sed -i '/^\[Resolve\]/a DNSStubListener=no' /etc/systemd/resolved.conf 2>/dev/null || true
        else
            echo -e "\n[Resolve]\nDNSStubListener=no" >> /etc/systemd/resolved.conf
        fi
    fi
fi

echo "Finished configuration script"
