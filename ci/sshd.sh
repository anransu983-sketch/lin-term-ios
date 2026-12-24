set -eu
mkdir -p /tmp/sshd/bin; cd /tmp/sshd
ssh-keygen -q -t ed25519 -N '' -f host; ssh-keygen -q -t ed25519 -N '' -f client
cp client.pub auth; printf %s "$(id -un)" > user
printf '#!/bin/sh\nexec /usr/bin/mktemp -d /tmp/tmp.XXXXXXXX\n' > bin/mktemp; printf '#!/bin/sh\nexec "$@"\n' > bin/nohup; chmod +x bin/mktemp bin/nohup
cat > cfg <<X
Port 2222
ListenAddress 127.0.0.1
HostKey /tmp/sshd/host
AuthorizedKeysFile /tmp/sshd/auth
StrictModes no
UsePAM no
PidFile /tmp/sshd/pid
SetEnv PATH=/tmp/sshd/bin:/usr/bin:/bin:/usr/sbin:/sbin
X
/usr/sbin/sshd -f cfg -E /tmp/sshd/log
ssh -i client -p 2222 -o StrictHostKeyChecking=no "$(cat user)@127.0.0.1" 'mktemp -d; echo ok'
