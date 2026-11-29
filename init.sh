#!/usr/bin/env bash
#
# Initial configuration for new Debian/Ubuntu installations
#

set -Eeuo pipefail

####################
# Basic checks
####################

if [[ ${EUID} -ne 0 ]]; then
    echo "Dieses Skript muss als root ausgeführt werden."
    echo "Beispiel: sudo bash $0"
    exit 1
fi

export DEBIAN_FRONTEND=noninteractive

TARGET_HOME="${HOME:-/root}"

cd "$TARGET_HOME"

echo "Starting initial server configuration ..."

####################
# Install tool set
####################

echo "Installing packages ..."

apt-get update

apt-get install -y \
    bash-completion \
    bmon \
    bpytop \
    ca-certificates \
    curl \
    distro-info \
    dnsutils \
    ethtool \
    git \
    htop \
    iftop \
    iotop \
    iproute2 \
    jq \
    lshw \
    lsof \
    mtr-tiny \
    nano \
    ncdu \
    net-tools \
    netcat-openbsd \
    nethogs \
    nload \
    nmon \
    openssl \
    pv \
    rsync \
    screen \
    sipcalc \
    smartmontools \
    sudo \
    sysbench \
    sysstat \
    tcpdump \
    tmux \
    traceroute \
    unzip \
    wget

# Optional tools:
#
# apt-get install -y \
#     fail2ban \
#     mc \
#     nmap \
#     swaks \
#     termshark \
#     ufw \
#     wireguard-tools

# Install a system information tool when available.
if apt-cache show fastfetch >/dev/null 2>&1; then
    apt-get install -y fastfetch
elif apt-cache show neofetch >/dev/null 2>&1; then
    apt-get install -y neofetch
else
    echo "Hinweis: Weder fastfetch noch neofetch ist in den Paketquellen verfügbar."
fi

####################
# Configure tmux
####################

echo "Configuring tmux ..."

TMUX_DIR="$TARGET_HOME/.tmux"
TPM_DIR="$TMUX_DIR/plugins/tpm"
TMUX_CONFIG_URL="https://raw.githubusercontent.com/RGMediatec/config/main/tmux/.tmux.conf"
TMUX_COMPLETION_URL="https://raw.githubusercontent.com/imomaliev/tmux-bash-completion/master/completions/tmux"

mkdir -p "$TMUX_DIR/plugins"

if [[ -d "$TPM_DIR/.git" ]]; then
    echo "Updating tmux plugin manager ..."
    git -C "$TPM_DIR" pull --ff-only
else
    rm -rf "$TPM_DIR"
    git clone --depth 1 \
        https://github.com/tmux-plugins/tpm \
        "$TPM_DIR"
fi

curl -fsSL \
    "$TMUX_CONFIG_URL" \
    -o "$TARGET_HOME/.tmux.conf"

mkdir -p "$TARGET_HOME/.local/share/bash-completion/completions"

curl -fsSL \
    "$TMUX_COMPLETION_URL" \
    -o "$TARGET_HOME/.local/share/bash-completion/completions/tmux"

if [[ -x "$TPM_DIR/bin/install_plugins" ]]; then
    "$TPM_DIR/bin/install_plugins" || {
        echo "Hinweis: Nicht alle tmux-Plugins konnten installiert werden."
    }
fi


####################
# SSH configuration
####################

echo "Configuring SSH ..."

SSH_DIR="$TARGET_HOME/.ssh"
AUTHORIZED_KEYS="$SSH_DIR/authorized_keys"
SSH_KEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIArKDvXiBMJ7QmccKV+p4CdCCsXlz2kXJ5P/XnKmEoa6 philipp@rgmediatec"

SSHD="/usr/sbin/sshd"
SSHD_CONFIG_DIR="/etc/ssh/sshd_config.d"
SSH_HARDENING_CONF="$SSHD_CONFIG_DIR/00-hardening.conf"
SSH_SECURITY_CONF="$SSHD_CONFIG_DIR/01-security.conf"
SSH_LEGACY_CONF="$SSHD_CONFIG_DIR/99-rgmediatec-init.conf"

####################
# Authorized keys
####################

install -d -o root -g root -m 700 "$SSH_DIR"
touch "$AUTHORIZED_KEYS"
chown root:root "$AUTHORIZED_KEYS"
chmod 600 "$AUTHORIZED_KEYS"

if ! grep -qxF "$SSH_KEY" "$AUTHORIZED_KEYS"; then
    printf '\n%s\n' "$SSH_KEY" >> "$AUTHORIZED_KEYS"
    echo "SSH public key added."
else
    echo "SSH public key already exists."
fi

####################
# SSH hardening
####################

(
    set -Eeuo pipefail

    # Backup SSH configuration.
    SSH_BACKUP="$(mktemp -d /root/ssh-backup-$(date +%F-%H%M%S)-XXXXXX)"
    cp -a /etc/ssh/. "$SSH_BACKUP/"

    echo "SSH configuration backup: $SSH_BACKUP"

    # Restore managed configuration files on failure.
    rollback_ssh() {
        local file

        echo "ERROR: Restoring previous SSH configuration ..."

        for file in \
            00-hardening.conf \
            01-security.conf \
            99-rgmediatec-init.conf
        do
            if [[ -f "$SSH_BACKUP/sshd_config.d/$file" ]]; then
                cp -a "$SSH_BACKUP/sshd_config.d/$file" \
                    "$SSHD_CONFIG_DIR/$file"
            else
                rm -f "$SSHD_CONFIG_DIR/$file"
            fi
        done

        echo "Previous SSH configuration restored."
    }

    trap '
        rc=$?
        if (( rc != 0 )); then
            rollback_ssh
        fi
        exit "$rc"
    ' EXIT

    mkdir -p "$SSHD_CONFIG_DIR"
    install -d -m 755 /run/sshd

    ####################
    # Host keys
    ####################

    # Generate missing host keys only.
    # Never replace existing host keys.

    if [[ ! -f /etc/ssh/ssh_host_ed25519_key ]]; then
        echo "Generating ED25519 host key ..."
        ssh-keygen -q -t ed25519 \
            -f /etc/ssh/ssh_host_ed25519_key -N ""
    fi

    if [[ ! -f /etc/ssh/ssh_host_rsa_key ]]; then
        echo "Generating 4096-bit RSA host key ..."
        ssh-keygen -q -t rsa -b 4096 \
            -f /etc/ssh/ssh_host_rsa_key -N ""
    fi

    RSA_BITS="$(
        ssh-keygen -lf /etc/ssh/ssh_host_rsa_key |
        awk '{print $1}'
    )"

    ####################
    # Detect SSH capabilities
    ####################

    echo "Detecting OpenSSH capabilities ..."

    ssh -V

    SUPPORTED_KEX="$(ssh -Q kex)"
    SUPPORTED_OPTIONS="$("$SSHD" -T -f /dev/null)"

    supports_option() {
        grep -qi "^${1} " <<< "$SUPPORTED_OPTIONS"
    }

    select_algorithms() {
        local supported="$1"
        local algorithm
        local selected=()

        shift

        for algorithm in "$@"; do
            if grep -qxF "$algorithm" <<< "$supported"; then
                selected+=("$algorithm")
            fi
        done

        local IFS=,
        printf '%s' "${selected[*]}"
    }

    ####################
    # Post-quantum KEX
    ####################

    KEX_ALGORITHMS="$(
        select_algorithms "$SUPPORTED_KEX" \
            mlkem768x25519-sha256 \
            sntrup761x25519-sha512 \
            sntrup761x25519-sha512@openssh.com
    )"

    if [[ -z "$KEX_ALGORITHMS" ]]; then
        echo "ERROR: No supported post-quantum KEX algorithms."
        echo "Please upgrade OpenSSH before applying hardening."
        exit 1
    fi

    echo "Selected KEX algorithms: $KEX_ALGORITHMS"

    ####################
    # Cryptographic hardening
    ####################

    echo "Writing $SSH_HARDENING_CONF ..."

    cat > "$SSH_HARDENING_CONF" <<EOF
# Managed by RGMediatec server-init
# Cryptographic SSH hardening

# Host keys
HostKey /etc/ssh/ssh_host_ed25519_key
EOF

    if (( RSA_BITS >= 3072 )); then
        echo "HostKey /etc/ssh/ssh_host_rsa_key" \
            >> "$SSH_HARDENING_CONF"
    else
        echo "WARNING: RSA host key is smaller than 3072 bits."
        echo "Existing RSA key will be preserved but not offered."
    fi

    cat >> "$SSH_HARDENING_CONF" <<EOF

# Hybrid post-quantum key exchange only
KexAlgorithms $KEX_ALGORITHMS

# Encryption
Ciphers chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes128-gcm@openssh.com,aes256-ctr,aes192-ctr,aes128-ctr

# Message authentication
MACs hmac-sha2-512-etm@openssh.com,hmac-sha2-256-etm@openssh.com,umac-128-etm@openssh.com

# Host key algorithms
HostKeyAlgorithms ssh-ed25519-cert-v01@openssh.com,rsa-sha2-512-cert-v01@openssh.com,rsa-sha2-256-cert-v01@openssh.com,ssh-ed25519,rsa-sha2-512,rsa-sha2-256

# Certificate signature algorithms
CASignatureAlgorithms sk-ssh-ed25519@openssh.com,ssh-ed25519,rsa-sha2-512,rsa-sha2-256

# Public key authentication algorithms
PubkeyAcceptedAlgorithms sk-ssh-ed25519-cert-v01@openssh.com,ssh-ed25519-cert-v01@openssh.com,rsa-sha2-512-cert-v01@openssh.com,rsa-sha2-256-cert-v01@openssh.com,sk-ssh-ed25519@openssh.com,ssh-ed25519,rsa-sha2-512,rsa-sha2-256

# Disable unused authentication mechanisms
GSSAPIAuthentication no
HostbasedAuthentication no
EOF

    if supports_option RequiredRSASize; then
        printf '\n# Minimum RSA key size\nRequiredRSASize 3072\n' \
            >> "$SSH_HARDENING_CONF"
    else
        echo "WARNING: RequiredRSASize is not supported."
    fi

    if supports_option GSSAPIKeyExchange; then
        echo "GSSAPIKeyExchange no" \
            >> "$SSH_HARDENING_CONF"
    fi

    ####################
    # Authentication and security
    ####################

    echo "Writing $SSH_SECURITY_CONF ..."

    cat > "$SSH_SECURITY_CONF" <<'EOF'
# Managed by RGMediatec server-init
# SSH authentication and connection security

# Authentication
PermitRootLogin prohibit-password
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
StrictModes yes

# Authentication limits
MaxAuthTries 3
LoginGraceTime 30

# Unauthenticated connection limits
MaxStartups 10:30:60

# Disable unused functionality
X11Forwarding no
PermitUserEnvironment no
PermitTunnel no
AllowAgentForwarding no

# Logging
LogLevel VERBOSE
EOF

    # Version-dependent connection protection.
    if supports_option PerSourceMaxStartups; then
        echo "PerSourceMaxStartups 5" \
            >> "$SSH_SECURITY_CONF"
    fi

    if supports_option PerSourceNetBlockSize; then
        echo "PerSourceNetBlockSize 32:128" \
            >> "$SSH_SECURITY_CONF"
    fi

    if supports_option PerSourcePenalties; then
        echo "PerSourcePenalties yes" \
            >> "$SSH_SECURITY_CONF"
    fi

    ####################
    # Permissions and cleanup
    ####################

    chown root:root \
        "$SSH_HARDENING_CONF" \
        "$SSH_SECURITY_CONF"

    chmod 644 \
        "$SSH_HARDENING_CONF" \
        "$SSH_SECURITY_CONF"

    # Remove obsolete configuration from previous init versions.
    rm -f "$SSH_LEGACY_CONF"

    ####################
    # Validate SSH configuration
    ####################

    echo "Validating SSH configuration ..."

    "$SSHD" -t

    EFFECTIVE_CONFIG="$("$SSHD" -T)"

    verify_setting() {
        if ! grep -qxF "$1" <<< "$EFFECTIVE_CONFIG"; then
            echo "ERROR: Expected SSH setting not applied: $1"
            exit 1
        fi
    }

    verify_setting "kexalgorithms $KEX_ALGORITHMS"
    verify_setting "pubkeyauthentication yes"
    verify_setting "passwordauthentication no"
    verify_setting "kbdinteractiveauthentication no"
    verify_setting "permitemptypasswords no"
    verify_setting "x11forwarding no"
    verify_setting "allowagentforwarding no"
    verify_setting "maxauthtries 3"
    verify_setting "logingracetime 30"

    if ! grep -qE \
        '^permitrootlogin (without-password|prohibit-password)$' \
        <<< "$EFFECTIVE_CONFIG"; then
        echo "ERROR: Unexpected PermitRootLogin setting."
        exit 1
    fi

    if supports_option RequiredRSASize; then
        verify_setting "requiredrsasize 3072"
    fi

    ####################
    # Reload SSH service
    ####################

    echo "Reloading SSH service ..."

    if systemctl is-active --quiet ssh.service; then
        systemctl reload ssh.service
    elif systemctl is-active --quiet sshd.service; then
        systemctl reload sshd.service
    elif systemctl is-active --quiet ssh.socket; then
        echo "SSH socket activation detected."
        echo "New SSH service instances will use the new configuration."
    else
        echo "ERROR: No active SSH service or socket found."
        exit 1
    fi

    # Configuration successfully applied.
    trap - EXIT

    echo "SSH hardening completed successfully."
    echo "SSH backup retained at: $SSH_BACKUP"
)

####################
# Show effective SSH settings
####################

echo
echo "Effective SSH security settings:"

"$SSHD" -T | grep -E \
    '^(kexalgorithms|ciphers|macs|hostkey|requiredrsasize|permitrootlogin|passwordauthentication|pubkeyauthentication|maxauthtries|maxstartups|persource)'

echo
echo "IMPORTANT: Test a new SSH connection before"
echo "closing your current session."


####################
# Aliases
####################

echo "Installing bash aliases ..."

ALIASES_URL="https://raw.githubusercontent.com/RGMediatec/config/main/cfg/.bash_aliases"

curl -fsSL \
    "$ALIASES_URL" \
    -o "$TARGET_HOME/.bash_aliases"

if ! bash -n "$TARGET_HOME/.bash_aliases"; then
    echo "Fehler: Die heruntergeladene .bash_aliases enthält Syntaxfehler."
    exit 1
fi

# Make sure interactive Bash sessions load ~/.bash_aliases.
BASHRC="$TARGET_HOME/.bashrc"

touch "$BASHRC"

if ! grep -qF 'if [ -f ~/.bash_aliases ]; then' "$BASHRC"; then
    cat >> "$BASHRC" <<'EOF'

# Load personal aliases
if [ -f ~/.bash_aliases ]; then
    . ~/.bash_aliases
fi
EOF
fi

# Loading aliases is optional here because this script normally runs
# non-interactively.
# shellcheck disable=SC1090
source "$TARGET_HOME/.bash_aliases"

####################
# Finish
####################

echo
echo "Initial configuration completed successfully."
echo "Open a new shell or run:"
echo
echo "    source ~/.bashrc"
echo
echo "A reboot is normally not required."
