# 0019: A Suspensão das atualizações é um gancho do pacman que, na dúvida, libera

Data: 2026-12-24
Status: aceita

## Contexto

Em 24/12/2026 uma atualização deixou máquinas sem iniciar, e o único canal para avisar as pessoas era o site. O dono pediu um jeito de o projeto impedir a atualização do sistema em todas as máquinas enquanto um defeito assim não for resolvido, e de liberá-la depois.

## Decisão

A Suspensão das atualizações é um gancho do `pacman` que roda antes da transação e a cancela. Ele só cancela diante de um arquivo válido, assinado com a chave que assina os pacotes, dizendo que há suspensão, e por no máximo sete dias a contar da assinatura. Em qualquer outra situação (sem rede, servidor fora, arquivo ilegível, assinatura errada, defeito do próprio mecanismo) a atualização passa. Só o dono do projeto suspende e libera.

## Por que assim

- **Gancho, e não um programa sempre ligado:** o `pacman` já chama os ganchos em todo caminho de atualização (terminal, Painel, Loja), e um gancho não tem processo para alguém encerrar.
- **Na dúvida, libera:** o contrário transformaria uma queda do nosso servidor, uma rede que barra o nosso endereço ou um erro nosso em máquinas que nunca mais recebem correções de segurança. A assinatura impede que um terceiro suspenda; o prazo impede que uma suspensão esquecida, ou uma chave perdida, prenda as máquinas.
- **A mesma chave dos pacotes:** quem pode suspender é exatamente quem pode publicar pacotes; não há segunda raiz de confiança.

## Consequências

- Uma máquina que não alcança o nosso servidor e nunca recebeu o arquivo atualiza sem proteção, como antes de existir a Suspensão.
- O gancho tem de rodar antes de todos os outros (um gancho do Arch apaga o kernel do `/boot` antes da transação) e o arquivo dele não pode ter nada que o `pacman` desconheça, porque isso para toda transação. As duas regras têm teste e são olhadas de novo no ensaio de cada envio.
- Quem tem a senha de administrador consegue desligar o gancho pelo terminal. Não há como impedir, e é a saída de emergência se o mecanismo falhar.
