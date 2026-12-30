#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Experimentar o KoemaOS numa VM com janela, sem tocar em nenhum disco da máquina.
#
# Uso: scripts/experimentar-iso.sh instalar [uefi|bios] [--com-rede]   liga a ISO mais nova, com um disco novo
#      scripts/experimentar-iso.sh ligar [--com-rede]                  liga o KoemaOS já instalado nesse disco
#      scripts/experimentar-iso.sh apagar                              apaga o disco e o resto da VM
#      --com-rede: a VM liga com internet, só desta vez; sem ela, a VM liga sem rede
#      VM_CPUS=0-15 antes do comando prende a VM a esses processadores; sem isso, ela usa qualquer um.
#
# Sem rede, dá para instalar e usar o KoemaOS, mas o navegador, a Loja e as atualizações ficam sem
# internet. Com --com-rede, a VM alcança a internet, esta máquina e a rede em que ela está; de fora,
# ninguém alcança a VM. A ISO é uma imagem de teste, com um usuário sem senha: ligue a rede só quando
# precisar dela.
#
# A ISO é a mais nova de ${XDG_CACHE_HOME:-~/.cache}/koema/iso/out/ (scripts/build-iso.sh; a de
# `--serial`, feita para testes sem tela, fica de fora). O disco
# da VM é um arquivo de 40 GiB (só ocupa o que for gravado) em
# ${XDG_CACHE_HOME:-~/.cache}/koema/experimentar/; a VM só enxerga esse arquivo e a ISO.
#
# A tela da VM abre numa janela, e é nela que se instala: o live abre a sessão do Koema e o
# atalho "Instalar o KoemaOS" da Barra de Tarefas abre o instalador. A ISO normal não tem console
# serial; este terminal só mostra o monitor do QEMU.
# Para fechar a VM à força: Ctrl+A e depois X, neste terminal.
set -eu

dir="${XDG_CACHE_HOME:-$HOME/.cache}/koema/experimentar"
disk="$dir/disco.qcow2"
code=/usr/share/edk2/x64/OVMF_CODE.4m.fd
vars=/usr/share/edk2/x64/OVMF_VARS.4m.fd

usage() {
    sed -n '4,8p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
}

action=${1:-}
[ $# -eq 0 ] || shift
mode=uefi
net=none
for arg; do
    case "$action $arg" in
    "instalar --com-rede"|"ligar --com-rede") net=user,model=virtio ;;
    "instalar uefi"|"instalar bios") mode=$arg ;;
    "instalar -"*|"ligar "*|"apagar "*) echo "opção desconhecida: $arg" >&2; usage ;;
    "instalar "*) echo "modo desconhecido: $arg (uefi ou bios)" >&2; exit 2 ;;
    esac
done

case "$action" in
instalar)
    iso=$(ls -t "${XDG_CACHE_HOME:-$HOME/.cache}"/koema/iso/out/*.iso 2>/dev/null | grep -v -- '-serial-' | head -1)
    [ -n "$iso" ] || { echo "nenhuma ISO em ~/.cache/koema/iso/out/ (rode scripts/build-iso.sh)" >&2; exit 1; }
    if [ -e "$disk" ]; then
        printf 'Já existe um disco de VM em %s. Apagar e começar de novo? [s/N] ' "$disk"
        read -r answer
        case "$answer" in s|S) ;; *) echo "Nada feito. Para ligar o que já está instalado: $0 ligar"; exit 0 ;; esac
    fi
    rm -rf "$dir"
    mkdir -p "$dir"
    qemu-img create -q -f qcow2 "$disk" 40G
    echo "$mode" > "$dir/modo"
    [ "$mode" = uefi ] && cp "$vars" "$dir/vars.fd"
    cdrom="-cdrom $iso -boot once=d"
    cat <<EOF

ISO: $(basename "$iso") ($mode)
Quando a sessão do Koema abrir na janela, clique em "Instalar o KoemaOS" na Barra de Tarefas:
o instalador abre numa janela de terminal, em texto. Depois da instalação a janela mostra o
KoemaOS instalado: o menu do GRUB, a senha do disco (se escolher criptografar) e a tela de login.
Depois de desligar, ligue de novo com: $0 ligar

EOF
    ;;
ligar)
    [ -e "$disk" ] || { echo "não há KoemaOS instalado: rode $0 instalar" >&2; exit 1; }
    mode=$(cat "$dir/modo")
    cdrom=
    ;;
apagar)
    rm -rf "$dir"
    echo "Apagado: $dir"
    exit 0
    ;;
*)
    usage
    ;;
esac

fw=
[ "$mode" = uefi ] && fw="-drive if=pflash,format=raw,readonly=on,file=$code -drive if=pflash,format=raw,file=$dir/vars.fd"

# The disk is always the file above (never a device); the paths are the cache's, without spaces.
# VM_CPUS in the environment (0-15, or 2,3) keeps the guest on those processors; without it, on any.
# shellcheck disable=SC2086
exec ${VM_CPUS:+taskset -c "$VM_CPUS"} nice -n 10 qemu-system-x86_64 -enable-kvm -cpu host -smp 4 -m 4096 \
    -machine q35 -vga std -display gtk,zoom-to-fit=on -name KoemaOS \
    $fw -drive "file=$disk,format=qcow2,if=virtio" $cdrom \
    -nic "$net" -serial mon:stdio
