#!/bin/sh
# Print the lock screen hint for the current PAM prompt, passed as $1.

if grep -q ' 0001 03 .* /run/irlume\.sock$' /proc/net/unix; then
    # A client is connected to irlumed: a face scan is in progress.
    hint='Scanning face...'
elif [ "$1" = 'Password: ' ] && grep -q 'pam_irlume' /etc/pam.d/hyprlock 2>/dev/null; then
    hint='Enter for face, or password'
else
    # A nonbreaking space lets Hyprlock replace the previous label with a blank texture.
    hint=${1:-&#160;}
fi
printf '<b>%s</b>\n' "$hint"
