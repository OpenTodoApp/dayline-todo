<!-- keywords: dados, rastreamento, análise, segurança, localização, calendário, criptografia, lgpd, gdpr, quem pode ver, privacidade, frase-senha, chave de recuperação, conta criptografada -->

# O que sai do seu dispositivo

O Dayline conversa com o servidor que você conecta e com nenhum serviço próprio. Não há conta do Dayline, nem publicidade, nem análise de uso.

## Onde ficam os seus dados

| Dados | Para onde vão |
| --- | --- |
| Tarefas, projetos e comentários | O seu servidor e este dispositivo |
| O que você busca | Fica neste dispositivo |
| Texto da Adição Rápida enquanto você digita | Por padrão, neste dispositivo. Só vai para o servidor se você ativar o reconhecimento no servidor. |
| Busca de endereços | O seu servidor e o provedor de mapas dele |
| A sua posição | Fica neste dispositivo |
| Eventos do calendário | Ficam neste dispositivo |
| Dados de login | As Chaves deste dispositivo e o seu servidor |

Se o seu servidor estiver atrás do Cloudflare, a conexão passa pelo Cloudflare. Quem mantém o seu servidor pode ter acesso ao que está guardado nele.

Com várias contas, o menu de compartilhamento precisa saber onde pode salvar. Para isso, o Dayline mantém os nomes das suas contas não criptografadas, os espaços de trabalho delas e **Padrão para Novas Tarefas** em uma pasta neste dispositivo que só o Dayline e suas extensões podem ler. Quando a Siri pergunta qual Entrada você quer, ela também recebe esses nomes. Contas criptografadas nunca são citadas pelo nome em nenhum dos dois casos.

Uma tarefa adicionada com a Siri ou o app Atalhos também pode ficar em espera nessa pasta. Isso acontece se a conta dela não estiver aberta e o Dayline não conseguir confirmar a tempo com o servidor que o espaço de trabalho ainda existe. O título da tarefa e a data, se houver, ficam ali sem criptografia até a tarefa ser adicionada à conta ou você sair dessa conta.

## Contas criptografadas

Se a sua conta usa criptografia de ponta a ponta, o Dayline só mostra as suas tarefas depois que você a desbloqueia. Uma nova sessão começa, por exemplo, quando você encerra e reabre o Dayline ou troca de servidor. O Dayline não salva a sua frase-senha nem a sua chave de recuperação.

- O Dayline reconhece uma conta criptografada quando você entra. Você a desbloqueia neste dispositivo a cada nova sessão com a frase-senha ou a chave de recuperação do app web do OpenTodo.
- Títulos, notas e nomes pessoais são criptografados no dispositivo antes de sincronizar.
- Projetos compartilhados continuam em texto simples. O Dayline pergunta antes de conteúdo pessoal ir para um projeto compartilhado e retém alterações que não consegue enviar com segurança.
- O Dayline não passa texto das tarefas para widgets nem Spotlight, então nada dele é salvo, indexado ou exibido em prévia ali. O widget **Hoje** recebe apenas o número de tarefas em Hoje depois que você desbloqueia a conta. Esse número pode ficar ali até o seu dia terminar, mesmo com o Dayline encerrado. Quando você salva de outro app, a nova tarefa fica criptografada neste dispositivo até o Dayline poder adicioná-la à conta desbloqueada. Ao sair da conta, as tarefas em espera são apagadas. As notificações nunca dizem o nome de uma tarefa. O reconhecimento da Adição Rápida no servidor e a busca de endereços ficam desativados, e os lembretes em um local não chegam.
- Com a conta desbloqueada, a busca no Dayline também encontra títulos e notas criptografados. A Siri, o app Atalhos, a Entrada Rápida no Mac e o Apple Watch também passam a funcionar, mas não com todas as tarefas. O Watch não salva as tarefas que mostra. O que você dita, diz à Siri ou coloca em um atalho passa pelo sistema antes que o Dayline possa criptografá-lo. Ao compartilhar, **Copiar Texto** coloca o texto sem criptografia na área de transferência. Outros apps podem lê-lo ali até você copiar outra coisa. Os novos rascunhos da Adição Rápida ficam só na memória e são perdidos quando a sessão termina.
- Ativar a criptografia, migrar tarefas existentes e alterar a frase-senha ou a chave de recuperação continuam no app web.

## Limites das contas criptografadas

Estes limites continuam valendo depois que você desbloqueia a conta:

- Os widgets mostram apenas um número. As suas tarefas não aparecem no Spotlight e os lembretes em um local não disparam.
- A conta nunca aparece em **Listas Combinadas** e não pode ser escolhida em **Padrão para Novas Tarefas**.
- Se uma alteração no próprio projeto compartilhado também afetar outros projetos, use o app web do OpenTodo, por exemplo para arquivar um projeto com subprojetos ativos. Com conexão, você ainda pode mover uma tarefa [diretamente para outro projeto compartilhado](shared-projects.md).
- Para concluir ou pular uma tarefa pessoal [que se repete](repeating-tasks.md) e tem um lugar, use o app web do OpenTodo.

## Mantenha o texto da Adição Rápida no dispositivo

Por padrão, o Dayline reconhece datas, prioridades e projetos neste dispositivo. Se você ativou o reconhecimento no servidor, desative **Usar o reconhecimento no servidor** em **Ajustes** › **Adição Rápida**. O seu texto só é enviado quando você salva a tarefa. **Reconhecer datas, prioridades e #projetos** pode continuar ativado.

## Outras vezes em que algo é repassado

- **Abrir no Mapas** passa aquele único local para o Apple Mapas.
- **Relatar um Problema** abre o GitHub no navegador com a versão do app, o tipo de dispositivo e a versão do sistema já preenchidos.
- **Copiar Diagnóstico** copia detalhes técnicos para você colar. Eles não contêm texto de tarefas, tokens nem o endereço do servidor.

Links para outros apps em notas, comentários e na origem das tarefas só abrem se você tiver permitido o app. A lista **Links para Outros Apps**, em **Ajustes** › **Privacidade**, começa vazia e é sincronizada com a sua conta. Antes de abrir um link, o Dayline mostra o endereço completo e pergunta a você. Você pode desativar essa pergunta para um app neste dispositivo. Para que o Dayline volte a perguntar, ative **Perguntar antes de abrir neste dispositivo**. Se você remover um app da lista, os links dele voltam a ser texto em todos os seus dispositivos.

Você encontra o mesmo resumo em **Ajustes** › **Privacidade**, com um link para a [política de privacidade](https://dayline-todo.app/privacy). Esta ajuda faz parte do app e funciona sem conexão.
