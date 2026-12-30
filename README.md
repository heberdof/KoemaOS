# KoemaOS

O KoemaOS é uma distribuição Linux **baseada no Arch Linux**, com o ambiente gráfico próprio do projeto, o [KoemaDE](https://github.com/heberdof/KoemaDE) (Koema Comp, Koema Shell, Painel de Configurações e Loja). Site: <https://koemaos.com.br>.

Este repositório tem o que faz do Arch o KoemaOS: os pacotes (receitas `PKGBUILD`), a imagem de instalação (ISO), o instalador (o Anaconda com as nossas mudanças: gráfico, com o de modo texto de reserva), a política de acompanhar o Arch e os scripts que montam tudo isso.

Idiomas: português (Brasil), inglês e espanhol. Licença: GPL-3.0-or-later (ver "Licença").

## O que tem aqui

| Pasta | O que é |
| --- | --- |
| `packaging/` | Uma pasta por pacote: `koema-comp`, `koema-shell`, `koema-painel`, `koema-loja`, `koema-login`, `koema-lock` e `koema-hw` (compilam uma versão do KoemaDE), `koema-onda` (o Onda, compilado de uma versão dele), `koema-revela` (o Revela, o editor de fotos, compilado de uma versão dele), `koemaos` (a política do sistema: serviços, polkit, PAM, sudo), `koemaos-aplicativos` (os aplicativos padrão), `koemaos-keyring` (o chaveiro do repositório), `koema-boot` (a aparência do boot: o tema do menu do GRUB e a animação), `koema-suspensao` (segura as atualizações do sistema enquanto o projeto as mantém suspensas), `greetd-koema` (o login com troca de senha vencida), `anaconda-koema` (o instalador), `anaconda-webui-koema` (a interface gráfica dele) e as bibliotecas Python que ele pede (`python-*`) |
| `iso/` | O perfil do archiso: pacotes da imagem, `pacman.conf`, o que muda no sistema vivo |
| `scripts/` | `build-package.sh`, `build-repo.sh`, `build-iso.sh`, `boot-iso.sh` e `experimentar-iso.sh`: montar um pacote, o repositório assinado e a imagem, e experimentar a imagem numa VM |
| `docs/` | `baixar-e-gravar.md` (conferir e gravar a imagem num pendrive), `politica-da-base.md` (como o KoemaOS acompanha o Arch) e as decisões (`docs/adr/`) |

## Como montar

Precisa do Docker (os pacotes e a imagem são montados em contêineres do Arch; nada é instalado na sua máquina).

```sh
scripts/build-package.sh koema-comp        # um pacote: monta, confere (namcap) e instala num Arch limpo
scripts/build-repo.sh --test-key        # o repositório pacman "koemaos", assinado com uma chave de teste
scripts/build-iso.sh                    # a imagem de instalação (koemaos-AAAA.MM.DD-x86_64.iso)
scripts/experimentar-iso.sh instalar    # liga a imagem numa VM (QEMU), sem rede, para instalar
scripts/experimentar-iso.sh ligar --com-rede    # liga o sistema já instalado, com internet
```

A imagem do sistema vivo é uma imagem de teste: o usuário `liveuser` não tem senha e usa `sudo` sem pedir senha, e a variante `build-iso.sh --serial` entra como root no console serial, sem senha. Use-as só para experimentar ou instalar numa máquina virtual ou num equipamento de teste, e nunca como um sistema instalado.

Os pacotes `koema-comp`, `koema-shell`, `koema-painel`, `koema-loja`, `koema-login`, `koema-lock` e `koema-hw` baixam o código do KoemaDE de uma versão (etiqueta) do repositório do KoemaDE. A versão está em `pkgver` de cada `PKGBUILD`; para mudá-la, `scripts/atualizar-somas.sh X.Y.Z` (precisa do `updpkgsums`, do pacote `pacman-contrib`). O restante dos pacotes não depende do KoemaDE.

Para testar mudanças locais do KoemaDE sem publicar uma etiqueta, troque temporariamente o `source` do `PKGBUILD` por um arquivo local (`makepkg` aceita `nome::file:///caminho/arquivo.tar.gz`).

## Publicar uma versão

1. No KoemaDE: etiqueta `vX.Y.Z`.
2. Aqui: `scripts/atualizar-somas.sh X.Y.Z` (muda `pkgver`, volta `pkgrel` para 1 e confere a soma do código baixado), e o commit com as novas somas. Se as receitas mudaram e a versão do KoemaDE não, dê também o `pkgrel`, um a mais que o publicado: `scripts/atualizar-somas.sh X.Y.Z N`.
3. Montar os pacotes, o repositório e a imagem (acima).

## Nota sobre navegador

O navegador padrão é o Firefox, dos espelhos do Arch; nenhum pacote deste repositório baixa binário de fora do Arch.

## Licença

GPL-3.0-or-later (arquivo `LICENSE`). Cada `PKGBUILD` declara a licença do que empacota; as mudanças (`*.patch`) sobre programas de terceiros seguem a licença do programa original. Veja `NOTICE.md`.

Para contribuir, `CONTRIBUTING.md`. O uso dos nomes e do logotipo do projeto está na seção "Nome e logotipo" de [`NOTICE.md`](NOTICE.md).
