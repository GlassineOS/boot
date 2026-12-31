# SPDX-License-Identifier: GPL-2.0-or-later
# make && make DESTDIR=… install     the tools (glassine-reboot, glassine-slot: a C compiler + linux-headers)
# make initramfs                    the boot initramfs, inside an Alpine of the target architecture
#                                   (busybox-static busybox-extras e2fsprogs cpio gzip)
PREFIX ?= /usr
SYSCONFDIR ?= /etc
CC ?= cc
CFLAGS ?= -Os -Wall

all: glassine-reboot glassine-slot glassine-layer

glassine-reboot: src/glassine-reboot.c
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $<

glassine-slot: src/glassine-slot.c
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $<

glassine-layer: src/glassine-layer.c
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $<

initramfs: initramfs.cpio.gz
initramfs.cpio.gz: initramfs/init initramfs/soft build-initramfs.sh lib/glassine-state.sh lib/glassine-root.sh lib/glassine-watchdog.sh
	sh build-initramfs.sh $@

install: glassine-reboot glassine-slot glassine-layer
	install -Dm755 sbin/glassine-bootimg $(DESTDIR)$(PREFIX)/sbin/glassine-bootimg
	install -Dm755 sbin/glassine-deploy $(DESTDIR)$(PREFIX)/sbin/glassine-deploy
	install -Dm644 conf/migrate.d/glassine-deploy.list $(DESTDIR)$(PREFIX)/share/glassine/migrate.d/glassine-deploy.list
	install -Dm755 sbin/glassine $(DESTDIR)$(PREFIX)/sbin/glassine
	ln -sf glassine $(DESTDIR)$(PREFIX)/sbin/apk
	install -Dm755 sbin/glassine-switch-hook $(DESTDIR)$(PREFIX)/sbin/glassine-switch-hook
	install -Dm755 sbin/glassine-hibernate $(DESTDIR)$(PREFIX)/sbin/glassine-hibernate
	install -Dm755 openrc/glassine-hibernate-setup $(DESTDIR)$(SYSCONFDIR)/init.d/glassine-hibernate-setup
	install -Dm755 openrc/glassine-switch $(DESTDIR)$(SYSCONFDIR)/init.d/glassine-switch
	install -Dm755 openrc/glassine-mount-ro $(DESTDIR)$(SYSCONFDIR)/init.d/glassine-mount-ro
	install -Dm755 openrc/glassine-restart $(DESTDIR)$(SYSCONFDIR)/init.d/glassine-restart
	install -Dm755 libexec/soft-start $(DESTDIR)$(PREFIX)/lib/glassine-boot/soft-start
	install -Dm755 sbin/glassine-first-start $(DESTDIR)$(PREFIX)/sbin/glassine-first-start
	install -Dm755 openrc/glassine-first-start $(DESTDIR)$(SYSCONFDIR)/init.d/glassine-first-start
	install -Dm755 sbin/glassine-deploy-accept $(DESTDIR)$(PREFIX)/sbin/glassine-deploy-accept
	install -Dm755 sbin/glassine-loader-mark $(DESTDIR)$(PREFIX)/sbin/glassine-loader-mark
	install -Dm755 sbin/glassine-boot-raw $(DESTDIR)$(PREFIX)/sbin/glassine-boot-raw
	install -Dm755 sbin/glassine-splash-store $(DESTDIR)$(PREFIX)/sbin/glassine-splash-store
	install -Dm755 sbin/glassine-loader-update $(DESTDIR)$(PREFIX)/sbin/glassine-loader-update
	install -Dm755 openrc/glassine-deploy-accept $(DESTDIR)$(SYSCONFDIR)/init.d/glassine-deploy-accept
	install -Dm755 sbin/glassine-update-check $(DESTDIR)$(PREFIX)/sbin/glassine-update-check
	install -Dm755 openrc/glassine-update-check $(DESTDIR)$(SYSCONFDIR)/init.d/glassine-update-check
	install -Dm644 lib/glassine-state.sh $(DESTDIR)$(PREFIX)/lib/glassine-boot/glassine-state.sh
	install -Dm644 lib/glassine-root.sh $(DESTDIR)$(PREFIX)/lib/glassine-boot/glassine-root.sh
	install -Dm644 lib/glassine-accounts.sh $(DESTDIR)$(PREFIX)/lib/glassine-boot/glassine-accounts.sh
	install -Dm644 lib/glassine-kernel.sh $(DESTDIR)$(PREFIX)/lib/glassine-boot/glassine-kernel.sh
	install -Dm644 lib/glassine-bootpart.sh $(DESTDIR)$(PREFIX)/lib/glassine-boot/glassine-bootpart.sh
	install -Dm644 lib/glassine-bootarea.sh $(DESTDIR)$(PREFIX)/lib/glassine-boot/glassine-bootarea.sh
	install -Dm755 build-boot-modules.sh $(DESTDIR)$(PREFIX)/lib/glassine-bootimg/build-boot-modules.sh
	install -Dm644 conf/boot-modules $(DESTDIR)$(PREFIX)/lib/glassine-bootimg/conf/boot-modules
	install -Dm644 lib/glassine-device.sh $(DESTDIR)$(PREFIX)/lib/glassine-boot/glassine-device.sh
	install -Dm755 sbin/glassine-device-seed $(DESTDIR)$(PREFIX)/sbin/glassine-device-seed
	install -Dm755 openrc/glassine-device-seed $(DESTDIR)$(SYSCONFDIR)/init.d/glassine-device-seed
	install -Dm755 sbin/glassine-devmode $(DESTDIR)$(PREFIX)/sbin/glassine-devmode
	install -Dm755 openrc/glassine-devmode $(DESTDIR)$(SYSCONFDIR)/init.d/glassine-devmode
	install -Dm755 networkmanager/60-glassine-devmode $(DESTDIR)$(PREFIX)/lib/NetworkManager/dispatcher.d/60-glassine-devmode
	install -Dm644 conf/deploy.conf.example $(DESTDIR)$(PREFIX)/share/glassine-boot/deploy.conf.example
	install -Dm755 sbin/glassine-reboot-clean $(DESTDIR)$(PREFIX)/sbin/glassine-reboot-clean
	install -Dm755 sbin/reboot $(DESTDIR)$(PREFIX)/sbin/reboot
	install -Dm755 sbin/poweroff $(DESTDIR)$(PREFIX)/sbin/poweroff
	install -Dm755 sbin/halt $(DESTDIR)$(PREFIX)/sbin/halt
	install -Dm755 openrc/glassine-reboot-reason $(DESTDIR)$(SYSCONFDIR)/init.d/glassine-reboot-reason
	install -Dm755 glassine-reboot $(DESTDIR)$(PREFIX)/sbin/glassine-reboot
	install -Dm755 glassine-slot $(DESTDIR)$(PREFIX)/sbin/glassine-slot
	install -Dm755 lib/glassine-bootimg-pack $(DESTDIR)$(PREFIX)/lib/glassine-bootimg/glassine-bootimg-pack
	install -Dm755 lib/glassine-blocklist $(DESTDIR)$(PREFIX)/lib/glassine-bootimg/glassine-blocklist
	install -Dm755 openrc/glassine-bootimg-promote $(DESTDIR)$(SYSCONFDIR)/init.d/glassine-bootimg-promote
	install -Dm644 conf/board.conf.example $(DESTDIR)$(PREFIX)/share/glassine-bootimg/board.conf.example
	install -d $(DESTDIR)$(SYSCONFDIR)/glassine-bootimg/post-promote.d $(DESTDIR)$(SYSCONFDIR)/glassine-bootimg/post-fail.d $(DESTDIR)$(SYSCONFDIR)/glassine-bootimg/health.d
	[ ! -e initramfs.cpio.gz ] || install -Dm644 initramfs.cpio.gz $(DESTDIR)$(PREFIX)/share/glassine-bootimg/initramfs.cpio.gz

check:
	sh test/bootimg/test.sh
	sh test/initramfs/test.sh
	sh test/modules/test.sh
	sh test/deploy/test.sh
	sh test/root/test.sh
	sh test/restart/test.sh
	sh test/firststart/test.sh
	sh test/replay/test.sh
	sh test/update/test.sh
	sh test/slot/test.sh
	sh test/blocklist/test.sh
	sh test/bootpart/test.sh
	sh test/bootarea/test.sh
	sh test/bootraw/test.sh
	sh test/features/test.sh
	sh test/seed/test.sh
	sh test/devmode/test.sh
	sh test/reboot/test.sh
	sh test/identity/test.sh
	sh test/openrc/test.sh
	sh test/trial/test.sh

clean:
	rm -f glassine-reboot glassine-slot glassine-layer initramfs.cpio.gz

.PHONY: all initramfs install check clean
