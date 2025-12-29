#!/bin/sh
set -eu

echo "Starting provisioning script"

# echo "Making configuration immutable"
# {{ .BusyBox }} chattr +i /etc/resolv.conf

# Configure proxy if available from host
{{- if ne .HTTPProxy "" }}
echo "Configuring HTTP proxy: {{ .HTTPProxy }}"
export http_proxy="{{ .HTTPProxy }}"
export HTTP_PROXY="{{ .HTTPProxy }}"
{{- else }}
echo "No HTTP proxy configured - using direct connection"
{{- end }}

{{- if ne .HTTPSProxy "" }}
echo "Configuring HTTPS proxy: {{ .HTTPSProxy }}"
export https_proxy="{{ .HTTPSProxy }}"
export HTTPS_PROXY="{{ .HTTPSProxy }}"
{{- else }}
echo "No HTTPS proxy configured - using direct connection"
{{- end }}


# Configure apt proxy if HTTP_PROXY is set
{{- if ne .HTTPProxy "" }}
echo "Configuring apt proxy"
cat > /etc/apt/apt.conf.d/95proxies <<'EOFPROXY'
Acquire::http::Proxy "{{ .HTTPProxy }}";
{{- if ne .HTTPSProxy "" }}
Acquire::https::Proxy "{{ .HTTPSProxy }}";
{{- else }}
Acquire::https::Proxy "{{ .HTTPProxy }}";
{{- end }}
EOFPROXY
{{- else }}
echo "No apt proxy configured - using direct connection"
{{- end}}

# Configure DNS - create static /etc/resolv.conf
# Remove symlink if it exists (systemd-resolved manages it)
if [ -L /etc/resolv.conf ]; then
    rm -f /etc/resolv.conf
fi

# Create static resolv.conf with DNS servers
cat > /etc/resolv.conf <<EOF
nameserver 8.8.8.8
nameserver 114.114.114.114
EOF

# Configure systemd-resolved to not manage /etc/resolv.conf
# We want to use static resolv.conf, so disable systemd-resolved's DNS stub listener
if [ -f /etc/systemd/resolved.conf ]; then
    # Backup original
    cp /etc/systemd/resolved.conf /etc/systemd/resolved.conf.bak 2>/dev/null || true
    # Disable DNS stub listener to prevent systemd-resolved from managing resolv.conf
    if ! grep -q "^DNSStubListener=" /etc/systemd/resolved.conf; then
        if grep -q "^\[Resolve\]" /etc/systemd/resolved.conf; then
            # Insert after [Resolve] section
            sed -i '/^\[Resolve\]/a DNSStubListener=no' /etc/systemd/resolved.conf 2>/dev/null || true
        else
            echo -e "\n[Resolve]\nDNSStubListener=no" >> /etc/systemd/resolved.conf
        fi
    else
        # Update existing DNSStubListener setting
        sed -i 's/^DNSStubListener=.*/DNSStubListener=no/' /etc/systemd/resolved.conf 2>/dev/null || true
    fi
fi

# Also configure systemd-resolved DNS servers (for its own use)
mkdir -p /etc/systemd/resolved.conf.d/
cat > /etc/systemd/resolved.conf.d/dns.conf <<EOF
[Resolve]
DNS=8.8.8.8 114.114.114.114
FallbackDNS=
Domains=
DNSSEC=no
EOF

echo "--- Network Diagnosis ---"
echo "Contents of /etc/resolv.conf:"
cat /etc/resolv.conf || echo "/etc/resolv.conf not found"
echo "---"
echo "systemd-resolved status:"
resolvectl status 2>/dev/null || echo "resolvectl not available"
echo "---"

# Install required packages if not already installed
PACKAGES="systemd systemd-sysv openssh-server sudo chrony linuxptp socat curl ca-certificates"
echo "Checking presence of the following packages: $PACKAGES"

MISSING=""

for pkg in $PACKAGES; do
    if ! dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q "install ok installed"; then
        echo "Package $pkg is missing, will install it."
        MISSING="$MISSING $pkg"
    fi
done

if [ -n "$MISSING" ]; then
    echo "Missing packages detected, installing:$MISSING"

    # 替换为阿里云镜像源（国内访问快速）
    # 自动检测系统类型和版本
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        DISTRO_ID="$ID"
        CODENAME=$(lsb_release -cs 2>/dev/null || echo "$VERSION_CODENAME")
        if [ -n "$CODENAME" ]; then
            case "$DISTRO_ID" in
                ubuntu)
                    echo "Detected Ubuntu, replacing sources with Aliyun mirror (China) for $CODENAME"
                    cat > /etc/apt/sources.list <<EOF
deb http://mirrors.aliyun.com/ubuntu/ $CODENAME main restricted universe multiverse
deb http://mirrors.aliyun.com/ubuntu/ $CODENAME-updates main restricted universe multiverse
deb http://mirrors.aliyun.com/ubuntu/ $CODENAME-backports main restricted universe multiverse
deb http://mirrors.aliyun.com/ubuntu/ $CODENAME-security main restricted universe multiverse
EOF
                    ;;
                debian)
                    echo "Detected Debian, replacing sources with Aliyun mirror (China) for $CODENAME"
                    cat > /etc/apt/sources.list <<EOF
deb http://mirrors.aliyun.com/debian/ $CODENAME main contrib non-free non-free-firmware
deb http://mirrors.aliyun.com/debian/ $CODENAME-updates main contrib non-free non-free-firmware
deb http://mirrors.aliyun.com/debian/ $CODENAME-backports main contrib non-free non-free-firmware
deb http://mirrors.aliyun.com/debian-security/ $CODENAME-security main contrib non-free non-free-firmware
EOF
                    ;;
                *)
                    echo "Warning: Unsupported distribution '$DISTRO_ID', keeping original sources"
                    ;;
            esac
        else
            echo "Warning: Could not detect distribution codename, keeping original sources"
        fi
    else
        echo "Warning: /etc/os-release not found, keeping original sources"
    fi

    apt-get -q update
    DEBIAN_FRONTEND=noninteractive DEBCONF_NOWARNINGS=yes apt-get -qq -o=Dpkg::Use-Pty=0 install -y --no-install-recommends $MISSING
    
    # After installing systemd, ensure resolv.conf is still static
    # systemd-resolved may have been enabled during package installation
    if [ -L /etc/resolv.conf ]; then
        echo "systemd package installation created symlink, removing it and recreating static file"
        rm -f /etc/resolv.conf
        cat > /etc/resolv.conf <<EOF
nameserver 8.8.8.8
nameserver 114.114.114.114
EOF
    fi
else
    echo "All required packages are already installed."
fi

echo "Setting up shell"
echo "export SHELL='/bin/bash'" >/etc/profile.d/shell.sh
echo "export PS1='\w \$ '" >/etc/profile.d/prompt.sh
echo "export PS1='\w \$ '" >>"/etc/profile"
echo "export PS1='\w \$ '" >>"/root/.bashrc"

echo "Use .bashrc and .profile"
echo "if [ -f ~/.bashrc ]; then source ~/.bashrc; fi; if [ -f ~/.profile ]; then source ~/.profile; fi" >>/etc/profile

echo "Remove root password"
passwd -d root

echo "Setting up chrony"
mkdir -p /etc/chrony
cat <<EOF >/etc/chrony/chrony.conf
refclock PHC /dev/ptp0 poll 2 dpoll 2
EOF

# Add a proxy config, as some environments expects it there (e.g. timemaster in Node Dockerimage)
echo "include /etc/chrony/chrony.conf" >/etc/chrony.conf

# Set chrony to run as root
mkdir -p /etc/systemd/system/chrony.service.d
cat <<EOF >/etc/systemd/system/chrony.service.d/override.conf
[Service]
ExecStart=
ExecStart=/usr/sbin/chronyd
User=root
Group=root
EOF

echo "Setting up SSH"
mkdir -p /etc/ssh
cat <<EOF >>/etc/ssh/sshd_config
PermitRootLogin yes
PermitEmptyPasswords yes
PasswordAuthentication yes
EOF

echo "Configuring swap to 128 MiB"
mkdir -p /swap
fallocate -l 128M /swap/swapfile
chmod 600 /swap/swapfile
mkswap /swap/swapfile

echo "Increasing inotify watch limit"
echo 'fs.inotify.max_user_watches=65536' | tee -a /etc/sysctl.conf

echo "Don't wait for ttyS0 (serial console kernel logs)"
# This is required when the Firecracker kernel args has specified console=ttyS0
systemctl mask serial-getty@ttyS0.service

echo "Disable network online wait"
systemctl mask systemd-networkd-wait-online.service

echo "Disable systemd-networkd to preserve kernel ip= configuration"
systemctl disable systemd-networkd.service
systemctl mask systemd-networkd.service

echo "Ensure systemd-resolved is configured and static resolv.conf is preserved"
# Check if systemd-resolved service exists (Ubuntu has it, Debian may not)
if systemctl list-unit-files | grep -q "^systemd-resolved.service"; then
    echo "systemd-resolved service found, configuring it"
    # Ensure systemd-resolved is enabled (it should be by default on Ubuntu)
    systemctl enable systemd-resolved.service 2>/dev/null || true

    if systemctl is-active --quiet systemd-resolved 2>/dev/null; then
        systemctl restart systemd-resolved
        # Wait a moment for restart
        sleep 1
        # Ensure static resolv.conf is still in place (systemd-resolved should not overwrite it now)
        if [ -L /etc/resolv.conf ]; then
            echo "WARNING: systemd-resolved recreated symlink, removing it and recreating static file"
            rm -f /etc/resolv.conf
            cat > /etc/resolv.conf <<EOF
nameserver 8.8.8.8
nameserver 114.114.114.114
EOF
        fi
    fi
else
    echo "systemd-resolved service not found (likely Debian without systemd-resolved), ensuring static resolv.conf"
    if [ -L /etc/resolv.conf ]; then
        echo "Removing symlink and creating static resolv.conf"
        rm -f /etc/resolv.conf
        cat > /etc/resolv.conf <<EOF
nameserver 8.8.8.8
nameserver 114.114.114.114
EOF
    fi
    # Make resolv.conf immutable to prevent any service from overwriting it
    chattr +i /etc/resolv.conf 2>/dev/null || true
fi

echo "Disable system first boot wizard"
# This was problem with Ubuntu 24.04, that differently calculate wizard should be called
# and Linux boot was stuck in wizard until envd wait timeout
systemctl mask systemd-firstboot.service

# Clean machine-id from Docker
rm -rf /etc/machine-id

echo "Linking systemd to init"
ln -sf /lib/systemd/systemd /usr/sbin/init

echo "Unlocking immutable configuration"
{{ .BusyBox }} chattr -i /etc/resolv.conf

echo "Finished provisioning script"

# Delete itself
rm -rf /etc/init.d/rcS
rm -rf /usr/local/bin/provision.sh

# Report successful provisioning
printf "0" > "{{ .ResultPath }}"
