<!-- keywords: login, iniciar sessão, token de api, cloudflare, url, conta, http, https, token de serviço, sair, oidc, chave-senha, passkey, provedor de identidade, pocketid, keycloak, authentik, trocar de servidor, adicionar servidor, listas combinadas -->

# Conectar o seu servidor

Você precisa de duas coisas: o endereço que você usa para abrir o OpenTodo no navegador e um token de API do app web do OpenTodo.

Se você usa criptografia de ponta a ponta, tenha em mãos a frase-senha ou a chave de recuperação do app web do OpenTodo. O Dayline a pede depois do login e a cada nova sessão. [O que sai do seu dispositivo](privacy.md) explica o que é criptografado e o que não está disponível para contas criptografadas.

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

No iPhone e no iPad, abra **Ajustes** › **Conta e Servidor** e escolha **Adicionar Servidor…**. No Mac, escolha *Arquivo* › **Adicionar Servidor…**. Depois, inicie sessão da mesma forma. O Dayline abre o novo servidor na hora.

Para trocar, use o menu com os seus servidores. Veja onde ele fica em [Encontrar o seu caminho](find-your-way.md). A troca de servidor vale para todas as janelas. As alterações ainda não sincronizadas continuam pertencendo ao servidor delas. Elas ficam neste dispositivo até o Dayline sincronizar esse servidor, por exemplo, quando você o seleciona de novo.

Os lembretes em um horário podem vir de todos os seus servidores, seja qual for o selecionado. Se **Lembretes** estiver ativado e as notificações forem permitidas, o Dayline também sincroniza os outros servidores quando você o abre e quando o sistema permite que ele atualize em segundo plano, mas não o tempo todo. Isso vale só para contas sem criptografia com a sessão ainda iniciada. Saiba mais em [Receber lembretes](reminders.md).

No menu com os seus servidores, **Gerenciar Servidores…** abre **Ajustes** › **Conta e Servidor** com todos eles. Ali você pode iniciar sessão de novo ou dar a um servidor um nome próprio. Esses nomes ficam neste dispositivo e não mudam nada no servidor.

**Listas Combinadas** mostra juntas as tarefas de vários servidores. No iPhone e no iPad, abra pelo mesmo menu; no Mac, em **Favoritos** na barra lateral ou pelo menu *Visualizar*. Você precisa de pelo menos dois servidores, e a conta selecionada não pode usar criptografia. Contas criptografadas nunca aparecem. Se um servidor exigir um novo início de sessão, as tarefas dele ficam ocultas até você selecioná-lo e iniciar sessão novamente.

Escolha uma lista, como “Entrada” ou “Próximas”, ou busque uma tarefa. “Nova Visualização” salva uma seleção de espaços de trabalho com o nome que você quiser. Enquanto essa visualização estiver selecionada, as listas e a busca abrangem só esses espaços de trabalho. As visualizações ficam neste dispositivo.

Os servidores não selecionados aparecem como “Cópia local” com o horário da última sincronização. “Atualizar” lê essas cópias de novo, mas não se conecta aos servidores. Quando você abre uma tarefa de outro servidor, todas as janelas mudam para esse servidor, que então é sincronizado.

Para adicionar uma tarefa, escolha “Nova Tarefa” e depois um servidor e um espaço de trabalho. Se você definiu **Padrão para Novas Tarefas** em **Ajustes** › **Adição Rápida** ou se só um espaço de trabalho é mostrado, a Adição Rápida abre direto nele. Adicionar em outro servidor também muda todas as janelas. Antes de digitar, confira o servidor e o espaço de trabalho na parte superior. Você só pode mudá-los enquanto a Adição Rápida estiver vazia.

## Saia

Para remover uma conta, troque para o servidor dela e deixe as alterações pendentes sincronizarem. Depois, escolha **Sair…** em **Ajustes** › **Conta e Servidor**. Com vários servidores, selecione antes na lista o que está aberto. Só essa conta e a cópia dela neste dispositivo são removidas. O que já está no servidor continua lá, e os seus outros servidores continuam conectados. O Dayline avisa antes se algumas alterações ainda não foram enviadas.

> [!IMPORTANT]
> Sair da conta também apaga projetos que existam apenas neste dispositivo. Após a restauração do servidor, talvez o Dayline não consiga confirmar que um projeto que era seu e que você compartilhou ainda é seu. Nesse caso, ele mantém o projeto neste dispositivo sem enviar nem apagar nada dele, mesmo depois que você ignorar a mensagem. Essa cópia pode ser a única, mesmo que não haja alterações aguardando. Veja [Resolver problemas de sincronização](fix-sync.md).

Quando você troca entre servidores conectados, cada cópia fica neste dispositivo. Mas, se você iniciar sessão de novo com um token de outra conta e confirmar a troca, essa conta substitui a atual. O Dayline então apaga a cópia da conta substituída, assim como ao sair da conta.

Não consegue iniciar sessão? Veja [Resolver problemas para iniciar sessão](fix-sign-in.md).
