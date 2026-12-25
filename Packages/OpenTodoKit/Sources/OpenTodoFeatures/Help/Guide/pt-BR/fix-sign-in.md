<!-- keywords: falha no login, token inválido, iniciar sessão de novo, expirado, inacessível, cloudflare bloqueando, sessão, 401, certificado, não funciona, oidc, chave-senha, passkey, provedor de identidade, pocketid, frase-senha, chave de recuperação, desbloquear, conta criptografada -->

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

Se você usa vários servidores, um ponto laranja na sua foto de conta ou ao lado do nome no topo da barra lateral pode indicar que outro servidor pede um novo início de sessão. Abra o menu ali e escolha o servidor marcado com **Iniciar Sessão Novamente…**. O Dayline então troca para ele e pede que você inicie sessão.

## Chaves-senha ou o seu próprio provedor não funcionam

Escolha **Continuar no Navegador**. Funciona com todos os métodos de login do seu servidor. Chaves-senha e Google não funcionam no login dentro do app, então um provedor que inicia sessão com chaves-senha, como o PocketID, precisa do navegador. O Cloudflare pode então pedir no navegador que você confirme o login.

## A página do navegador travou

Recarregue a página no navegador. Você também pode cancelar e escolher **Iniciar Sessão com Código por E-mail**, que fica dentro do app. Google e chaves-senha só funcionam no navegador.

## O Cloudflare bloqueia o app

Se você vir **O Cloudflare está bloqueando o app**, só o responsável pelo servidor pode resolver. Ele precisa de uma regra que deixe a API do OpenTodo passar.

## Sua conta usa criptografia de ponta a ponta

Depois do login, o Dayline pede a frase-senha ou a chave de recuperação do app web do OpenTodo. Ele pede de novo a cada nova sessão e precisa de uma conexão com o seu servidor para desbloquear a conta. Veja [O que sai do seu dispositivo](privacy.md).

Se você cancelar, as suas tarefas continuam ocultas. Escolha **Desbloquear** para tentar de novo. Se, em vez disso, você sair da conta, perderá as alterações ainda não sincronizadas e os projetos que existam apenas neste dispositivo. O Dayline não consegue redefinir uma frase-senha esquecida. Use sua chave de recuperação ou o app web.

Se a criptografia foi ativada depois do seu login, ou se você usou a conta com uma versão anterior do Dayline, o Dayline pode pedir que você inicie sessão de novo. Escolha **Iniciar Sessão** na mensagem. Não saia da conta antes, porque as alterações ainda não sincronizadas e os projetos que existam apenas neste dispositivo seriam perdidos. Nunca apague o app ou os dados dele para passar do desbloqueio.

Ainda não deu certo? [Obter suporte](get-support.md).
