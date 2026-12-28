#!/bin/sh
# test/devmode: developer access over Wi-Fi and approving a computer (specs/017), with
# a real OpenSSH server and client on loopback addresses and a stand-in nmcli that reads
# the network from files. Runs in a plain Alpine container.
set -u
fails=0
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); sed 's/^/     /' $W/out; fi; }
W=/w; mkdir -p $W/bin $W/net /run/glassine/userdata/media/glassine; : > $W/out
apk add -q openssh-server openssh-client openssh-keygen >/dev/null
sed -i 's/^root:[^:]*/root:*/' /etc/shadow
install -m755 /p/sbin/glassine-devmode /usr/sbin/glassine-devmode
echo d1 > /run/glassine/booted; : > $W/cmdline
DM=/run/glassine/userdata/media/glassine/devmode R=/run/glassine-devmode
cat > $W/bin/nmcli <<'NMCLI'
#!/bin/sh
N=/w/net
case "$*" in
"-t -f TYPE,UUID,DEVICE connection show --active") echo "bridge:x:docker0"; [ ! -e $N/uuid ] || echo "802-11-wireless:$(cat $N/uuid):wlan0" ;;
"-g IP4.ADDRESS device show wlan0") cat $N/addr 2>/dev/null ;;
"-e no -g connection.id connection show "*) cat $N/name ;;
"-g 802-11-wireless-security.key-mgmt connection show "*) cat $N/sec ;;
esac
NMCLI
chmod 755 $W/bin/nmcli
net() {
    if [ -z "${1:-}" ]; then rm -f $W/net/uuid; return; fi
    echo "$1" > $W/net/uuid; echo "$2/24" > $W/net/addr; echo "$3" > $W/net/sec; echo "Net: $1" > $W/net/name
}
dm() { PATH="$W/bin:$PATH" GLASSINE_PROC_CMDLINE=$W/cmdline GLASSINE_DEVMODE_PORT=2222 glassine-devmode "$@" > $W/out 2>&1; }
says() { dm state; grep -qx -- "$1" $W/out; }
# a computer, at 127.0.0.9: S KEY ADDRESS COMMAND
S() {
    _k=$1 _a=$2; shift 2
    ssh -n -b 127.0.0.9 -p 2222 -i $W/$_k -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR root@"$_a" "$@"
}
fp() { ssh-keygen -lf $W/$1.pub | cut -d' ' -f2; }
offer() { _i=0; while [ $_i -lt 50 ]; do says "offer $(fp $1) .*" && return 0; sleep 0.1; _i=$((_i + 1)); done; return 1; }
listens() { netstat -ltn | awk '/:2222 /{print $4}'; }
for k in pc pc2 pc3; do ssh-keygen -q -t ed25519 -N '' -f $W/$k; done

ok "off: no server, nothing wanted" "dm state && grep -qx wifi=off $W/out && grep -qx usb=none $W/out && ! dm wanted"
ok "wifi on without a network: refused" "! dm wifi on && grep -q 'not on a network' $W/out && says wifi=off"
for s in '' none owe; do
    net open1 127.0.0.2 "$s"
    ok "an open network (${s:-no protection}) can't be approved" "says here=open && ! dm wifi on && says wifi=off"
done
net home 127.0.0.2 wpa-psk
ok "a protected network, not approved yet" "says here=other && says 'network=Net: home'"
ok "wifi on: listens on its address there, and says so to everyone" "dm wifi on && says wifi=on && says here=ok && says wifi_addr=127.0.0.2 && [ \"\$(cat /run/glassine/devmode)\" = wifi ] && [ \$(stat -c %a /run/glassine/devmode) = 644 ]"
ok "and nowhere else" "[ \"\$(listens)\" = 127.0.0.2:2222 ]"
ok "on until the next start only" "says keep=0 && [ ! -e $DM/wifi ]"

ok "an unknown computer while none is expected: refused at once, nothing noted" "! S pc 127.0.0.2 true 2>/dev/null && [ ! -e $R/offers ]"
ok "pair" "dm pair && says pairing=1"
S pc 127.0.0.2 echo in > $W/pc.out 2>&1 & P=$!
ok "its fingerprint and its own address are shown" "offer pc && says \"offer $(fp pc) ssh-ed25519 127.0.0.9\""
ok "allowed: that connection goes through" "dm allow $(fp pc) && wait $P && [ \"\$(cat $W/pc.out)\" = in ]"
ok "it is on the list, with where it came from and the day" "dm keys && grep -qx \"$(fp pc) ED25519 127.0.0.9 $(date +%Y-%m-%d)\" $W/out && says \"computer $(fp pc) .*\""
ok "the developer folder's file is root's alone" "[ \$(stat -c %a $DM/authorized_keys) = 600 ]"
S pc2 127.0.0.2 true 2>/dev/null & P=$!
ok "denied: refused, and not shown again" "offer pc2 && dm deny $(fp pc2) && ! wait $P && ! S pc2 127.0.0.2 true 2>/dev/null && ! says 'offer .*'"
ok "an answer to nobody" "! dm allow $(fp pc3) && ! dm allow 'SHA256:x;y' && ! dm allow nonsense"
ok "pair off: nothing is noted any more" "dm pair off && ! says pairing=1 && [ ! -e $R/offers ]"
ok "a known computer gets in without waiting" "S pc 127.0.0.2 true"
echo hi > $W/f; echo "put $W/f $W/g" > $W/batch
ok "files can be copied (sftp)" "sftp -P 2222 -i $W/pc -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -b $W/batch root@127.0.0.2 > $W/out 2>&1 && cmp $W/f $W/g"
ok "a password isn't even asked for" "ssh -n -p 2222 -o PubkeyAuthentication=no -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@127.0.0.2 true 2>&1 | grep -q 'Permission denied (publickey)'"
dm pair
for i in 1 2 3 4 5 6 7; do
    ssh-keygen -q -t ed25519 -N '' -f $W/m$i
    glassine-devmode offered 10.0.0.99 ssh-ed25519 "$(cut -d' ' -f2 $W/m$i.pub)" "$([ $((i % 2)) = 0 ] && echo "10.0.0.$i 5 10.0.0.99 22" || echo "10.0.0.99 22 10.0.0.$i 5")" > /dev/null &
done
sleep 2
ok "the computer's address, whichever of the two the SSH server puts first" "says 'offer .* 10.0.0.[1-7]' && ! grep -q 10.0.0.99 $W/out"
ok "five at most are noted" "dm state && [ \$(grep -c '^offer ' $W/out) = 5 ]"
dm pair off; dm pair
glassine-devmode offered b 'ssh-x y' AAAA 'a 1'; glassine-devmode offered b ssh-ed25519 'AAAA/../x y' 'a 1'
ok "a key with something else in it isn't" "[ ! -e $R/offers ]"
dm pair off

net home 127.0.0.3 wpa-psk; dm wifi sync
ok "another address: it follows" "says wifi_addr=127.0.0.3 && S pc 127.0.0.3 true && ! S pc 127.0.0.2 true 2>/dev/null"
S pc 127.0.0.3 sleep 60 & P=$!; sleep 1
net cafe 127.0.0.4 wpa-psk; dm wifi sync
ok "another network: nothing listens, the open connection ends" "says here=other && [ -z \"\$(listens)\" ] && [ ! -e /run/glassine/devmode ] && ! wait $P"
ok "wifi here approves it, too" "dm wifi here && says wifi_addr=127.0.0.4 && [ \$(wc -l < $DM/networks) = 2 ]"
net; dm wifi sync
ok "no network: nothing listens" "says here=offline && says wifi=on && [ -z \"\$(listens)\" ]"
net home 127.0.0.2 wpa-psk; dm wifi sync
ok "back home: it listens again" "says wifi_addr=127.0.0.2"
SP=$(cat $R/sshd-wifi.pid); dm wifi sync
ok "nothing changed: the same server" "[ \$(cat $R/sshd-wifi.pid) = $SP ]"
ok "a restart ends it" "dm stop && ! dm wanted && dm start && says wifi=off && [ -z \"\$(listens)\" ]"
ok "keep: across a restart" "dm wifi on && dm wifi keep on && dm stop && rm -rf $R && dm wanted && dm start && says wifi_addr=127.0.0.2 && S pc 127.0.0.2 true"
ok "the host key's fingerprint" "says \"device=$(ssh-keygen -lf $DM/ssh_host_ed25519_key.pub | cut -d' ' -f2)\""
ok "keep off: on until the next start again" "dm wifi keep off && says wifi=on && says keep=0 && [ ! -e $DM/wifi ]"

printf '# by hand\nssh-ed25519 %s a b c' "$(cut -d' ' -f2 $W/pc3.pub)" >> $DM/authorized_keys
S pc 127.0.0.2 sleep 60 & P=$!; sleep 1
ok "removed: its open connection ends, it is refused; lines written by hand stay" "dm remove $(fp pc) && ! wait $P && ! S pc 127.0.0.2 true 2>/dev/null && dm keys && [ \"\$(cat $W/out)\" = \"$(fp pc3) ED25519 a b c\" ] && grep -qx '# by hand' $DM/authorized_keys && S pc3 127.0.0.2 true"
ok "removing one that isn't there" "! dm remove $(fp pc)"
S pc3 127.0.0.2 sleep 60 & P=$!; sleep 1
ok "wifi off: the open connection ends, the networks are forgotten" "dm wifi off && ! wait $P && says wifi=off && says here=other && [ ! -e $DM/networks ] && [ -z \"\$(listens)\" ]"
echo "$fails failed"
[ $fails = 0 ]
