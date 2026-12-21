<!-- keywords: dados, rastreamento, análise, segurança, localização, calendário, criptografia, lgpd, gdpr, quem pode ver, privacidade -->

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

## Contas criptografadas na versão 1.0

O Dayline não consegue desbloquear texto criptografado. Ele mostra um marcador no lugar de títulos de tarefas, notas, nomes de projetos, nomes de seções e nomes de etiquetas protegidos. Você ainda pode alterar uma data de vencimento ou concluir uma tarefa se tiver permissão.

O Dayline não criptografa texto novo com a chave da sua conta. Isso inclui o texto que você adiciona offline e sincroniza depois. Use o app web do OpenTodo desbloqueado para conteúdo pessoal, incluindo cópias e movimentações entre projetos compartilhados e pessoais. Projetos compartilhados usam texto simples. Se não tiver certeza de que a criptografia está ativada, verifique no app web antes de digitar texto.

## Contas criptografadas na versão 1.1

A versão 1.1 está em desenvolvimento e ainda não foi lançada. A seção acima descreve a versão 1.0. O que está previsto para a 1.1 ainda pode mudar:

- O Dayline reconhece uma conta criptografada quando você entra. Você a desbloqueia neste dispositivo a cada nova sessão com a frase secreta ou a chave de recuperação do app web do OpenTodo.
- Títulos, notas e nomes pessoais são criptografados no dispositivo antes de sincronizar.
- Projetos compartilhados continuam em texto simples. O Dayline pergunta antes de conteúdo pessoal ir para um projeto compartilhado e retém alterações que não consegue enviar com segurança.
- Widgets, Compartilhar, Spotlight, Siri, Apple Watch e notificações não mostram conteúdo de uma conta criptografada, mesmo desbloqueada. O reconhecimento da Adição Rápida no servidor e a busca de endereços ficam desativados.
- Ativar a criptografia, migrar tarefas existentes e alterar a frase secreta ou a chave de recuperação continuam no app web.

## Mantenha o texto da Adição Rápida no dispositivo

Desative **Reconhecer datas, prioridades e #projetos** em **Ajustes** › **Adição Rápida**. O seu texto só é enviado quando você salva a tarefa.

## Outras vezes em que algo é repassado

- **Abrir no Mapas** passa aquele único local para o Apple Mapas.
- **Relatar um Problema** abre o GitHub no navegador com a versão do app, o tipo de dispositivo e a versão do sistema já preenchidos.
- **Copiar Diagnóstico** copia detalhes técnicos para você colar. Eles não contêm texto de tarefas, tokens nem o endereço do servidor.

Você encontra o mesmo resumo em **Ajustes** › **Privacidade**, com um link para a [política de privacidade](https://dayline-todo.app/privacy). Esta ajuda faz parte do app e funciona sem conexão.
