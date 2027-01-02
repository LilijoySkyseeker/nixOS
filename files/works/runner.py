"""One socket connection from the keeper owns the lifetime of one QEMU."""
import os
import re
import select
import socket
import subprocess
import sys


def run(control, slot):
    control.settimeout(5)
    request = control.makefile("rb").readline(128)
    qemu = os.environ["WORKS_QEMU"]
    if request == b"check\n":
        # The real unit must have KVM access inside its device sandbox.
        os.close(os.open("/dev/kvm", os.O_RDWR))
        subprocess.run([qemu, "--version"], check=True, stdout=subprocess.DEVNULL, timeout=5)
        control.sendall(b"ok\n")
        return
    if not re.fullmatch(rb"/nix/store/[a-z0-9]{32}-works[.]img\n", request):
        return
    image = request.decode("ascii").rstrip()
    address = f"/run/works-{slot}/http"
    command = [
        qemu, "-nodefaults", "-no-user-config", "-display", "none",
        "-monitor", "none", "-serial", "none", "-no-reboot",
        "-machine", "q35,accel=kvm", "-cpu", "host,vmx=off,svm=off",
        "-m", "768", "-smp", "1", "-device", "virtio-rng-pci",
        "-sandbox", "on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny",
        "-drive", f"file={image},format=raw,if=virtio,snapshot=on,werror=report",
        "-netdev", f"user,id=net0,ipv6=off,restrict=on,hostfwd=unix:{address}-:8080",
        "-device", "virtio-net-pci,netdev=net0",
    ]
    with subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL) as vm:
        try:
            control.sendall(b"ok\n")
            while vm.poll() is None and not select.select([control], [], [], 0.25)[0]:
                pass
        finally:
            if vm.poll() is None:
                vm.terminate()
                try:
                    vm.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    vm.kill()


with socket.socket(fileno=0) as client:
    run(client, sys.argv[1])
