<!-- keywords: falha no login, token inválido, iniciar sessão de novo, expirado, inacessível, cloudflare bloqueando, sessão, 401, certificado, não funciona, oidc, chave-senha, passkey, provedor de identidade, pocketid -->

# Resolver problemas para iniciar sessão

A maioria dos problemas vem do endereço, do token ou de um login expirado do Cloudflare. As suas tarefas e as alterações não enviadas ficam no dispositivo enquanto você resolve.

## O Dayline não encontra o servidor

1. Abra o mesmo endereço no navegador deste dispositivo.
2. Se também não carregar ali, o problema é o servidor ou a sua rede.
3. Confira o endereço no Dayline. Servidores públicos precisam de `https://`.
4. Para um servidor em casa, conecte-se à rede de casa e permita que o Dayline use a rede local nos ajustes do sistema.

## O token não funciona

Copie o token de novo, sem espaços antes ou depois. Se o Dayline disser **Este token não pode sincronizar**, crie um novo no app web do OpenTodo com *Full access* para todos os espaços de trabalho.

## O Dayline pede para iniciar sessão de novo

Com o Cloudflare Access, o seu login termina depois de um tempo definido pelo responsável pelo servidor. Escolha **Iniciar Sessão** na mensagem e faça login mais uma vez. As alterações feitas nesse meio-tempo são enviadas depois.

## Chaves-senha ou o seu próprio provedor não funcionam

Escolha **Continuar no Navegador**. Funciona com todos os métodos de login do seu servidor. Chaves-senha e Google não funcionam no login dentro do app, então um provedor que inicia sessão com chaves-senha, como o PocketID, precisa do navegador. O Cloudflare pode então pedir no navegador que você confirme o login.

## A página do navegador travou

Recarregue a página no navegador. Você também pode cancelar e escolher **Iniciar Sessão com Código por E-mail**, que fica dentro do app. Google e chaves-senha só funcionam no navegador.

## O Cloudflare bloqueia o app

Se você vir **O Cloudflare está bloqueando o app**, só o responsável pelo servidor pode resolver. Ele precisa de uma regra que deixe a API do OpenTodo passar.

## Sua conta usa criptografia de ponta a ponta

A versão 1.0 faz login, mas mostra um marcador no lugar do texto criptografado. Veja [O que sai do seu dispositivo](privacy.md).

A versão 1.1 está em desenvolvimento e ainda não foi lançada. Está previsto que ela peça, depois do login, a frase secreta ou a chave de recuperação do app web do OpenTodo. Se você cancelar, pode tentar de novo ou sair. O Dayline não consegue redefinir uma frase secreta esquecida. Use sua chave de recuperação ou o app web.

Se você usou uma conta criptografada com uma versão anterior, deixe as alterações pendentes sincronizarem antes de sair e entrar de novo. Nunca apague o app ou os dados dele para passar do desbloqueio.

Ainda não deu certo? [Obter suporte](get-support.md).
