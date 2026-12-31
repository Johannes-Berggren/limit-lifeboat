#!/bin/bash
# Register a reviewed, user-owned Terminal shortcut on this Mac only.
set -euo pipefail
umask 077
export LC_ALL=C
domain=com.limitlifeboat.app

fail() { printf '%s\n' "$*" >&2; exit 1; }
[[ $# -eq 3 ]] || fail "Usage: $0 <host_id> <account_uuid> <local.command|--unlink>"
host=$1
account=$(printf '%s' "$2" | /usr/bin/tr '[:lower:]' '[:upper:]')
[[ $host =~ ^host_[a-z0-9]{1,64}$ ]] || fail 'Invalid Mac ID.'
[[ $account =~ ^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$ ]] || fail 'Invalid membership ID.'
key="bbLocalShortcut.$host.$account"
if [[ $3 == --unlink ]]; then
    /usr/bin/defaults delete "$domain" "$key"
    echo 'Shortcut unlinked. Its file remains on this Mac.'
    exit 0
fi

source_file=$3
if [[ $source_file != /* ]]; then source_file="$PWD/$source_file"; fi
[[ $source_file == *.command && -f $source_file && -O $source_file && ! -L $source_file ]] ||
    fail 'Choose your own local .command file.'
size=$(/usr/bin/stat -f '%z' "$source_file")
(( size > 0 && size <= 65536 )) || fail 'Expected a nonempty shortcut of at most 64 KiB.'
support="$HOME/Library/Application Support/LimitLifeboat"
root="$support/Local Shortcuts"
[[ -d $support && -O $support && ! -L $support ]] || fail 'Start Limit Lifeboat on this Mac first.'
for folder in "$root" "$root/$host"; do
    if [[ ! -e $folder ]]; then /bin/mkdir -m 700 "$folder"; fi
    [[ -d $folder && -O $folder && ! -L $folder && $(/usr/bin/stat -f '%Lp' "$folder") == 700 ]] ||
        fail 'Expected private shortcut directories owned by this user.'
done

target="$root/$host/$account.command"
if [[ ! -e $target && ! -L $target ]]; then
    # Preserve quarantine metadata. Never overwrite an existing shortcut.
    /bin/cp -n "$source_file" "$target"
    /bin/chmod 700 "$target"
fi
[[ -f $target && -O $target && ! -L $target && $(/usr/bin/stat -f '%Lp:%l' "$target") == 700:1 ]] ||
    fail 'Expected a private, executable shortcut with no links.'
/usr/bin/cmp -s "$source_file" "$target" ||
    fail 'An existing shortcut differs. Review and update the installed copy before pinning again.'
digest=$(/usr/bin/shasum -a 256 < "$target" | /usr/bin/cut -c 1-64)
/usr/bin/defaults write "$domain" "$key" -string "$digest"
echo 'Shortcut pinned on this Mac. Reopen Mac usage to see Open locally.'
