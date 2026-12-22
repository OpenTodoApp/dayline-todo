<!-- keywords: login, iniciar sessão, token de api, cloudflare, url, conta, http, https, token de serviço, sair, oidc, chave-senha, passkey, provedor de identidade, pocketid, keycloak, authentik -->

# Conectar o seu servidor

Você precisa de duas coisas: o endereço que você usa para abrir o OpenTodo no navegador e um token de API do app web do OpenTodo.

Se você usa criptografia de ponta a ponta, leia [O que sai do seu dispositivo](privacy.md) antes de iniciar sessão. Use o app web do OpenTodo para trabalhar com texto criptografado.

## Crie um token

1. Abra o OpenTodo no navegador.
2. Vá até *Settings › Integrations › API tokens*.
3. Crie um token com *Full access* e copie-o. Um token somente leitura não consegue salvar as suas alterações.

## Inicie sessão

1. No Dayline, escolha **Conectar um Servidor**.
2. Digite o **Endereço do servidor**, por exemplo `opentodo.example.com`, e escolha **Continuar**.
3. Cole o seu token em **Token de API** e escolha **Iniciar Sessão**.

> [!IMPORTANT]
> O Dayline aceita `http://` apenas em redes locais. O HTTP envia o seu token e as suas tarefas sem criptografia. Use HTTPS sempre que possível. Com HTTP, confira o endereço na tela do token e permita a conexão só em uma rede confiável. Se você voltar à tela do endereço, o Dayline pergunta de novo.

Depois, o Dayline carrega uma cópia das suas tarefas neste dispositivo. Repita esses passos em cada iPhone, iPad ou Mac. O Apple Watch usa a conta selecionada no seu iPhone.

## Se o Cloudflare Access protege o seu servidor

O Dayline percebe a proteção e pergunta como passar por ela. **Continuar no Navegador** abre o login no seu navegador. Funciona com todos os métodos de login do seu servidor, como Google, GitHub, chaves-senha ou o seu próprio provedor de identidade, como PocketID, Authentik ou Keycloak. **Iniciar Sessão com Código por E-mail** abre o login dentro do app, para um PIN de uso único por e-mail. Com um token de serviço do responsável pelo servidor, escolha **Usar Token de Serviço**. Depois disso, você ainda precisa do seu token do OpenTodo.

## Use vários servidores

Em **Ajustes** › **Conta e Servidor**, escolha “Adicionar Servidor” e inicie sessão da mesma forma. A troca de servidor vale para todas as janelas. Só o servidor selecionado é sincronizado. As tarefas ainda não sincronizadas ficam com o servidor delas e são enviadas quando você o seleciona de novo.

Só o servidor selecionado pode enviar notificações. Os lembretes dos outros servidores ficam em pausa. Quando você seleciona um servidor de novo, os lembretes dele que ainda estão por vir são retomados, inclusive os adiados. Os que já passaram ficam em silêncio.

Você pode dar a cada servidor um nome próprio. Esses nomes ficam neste dispositivo e não mudam nada no servidor.

## Saia

Para remover uma conta, selecione o servidor dela e deixe as alterações pendentes sincronizarem. Depois, escolha **Sair…** em **Ajustes** › **Conta e Servidor**. Só essa conta e a cópia dela neste dispositivo são removidas. As suas tarefas ficam no servidor, e os seus outros servidores continuam conectados. O Dayline avisa antes se algumas alterações ainda não foram enviadas.

Não consegue iniciar sessão? Veja [Resolver problemas para iniciar sessão](fix-sign-in.md).
