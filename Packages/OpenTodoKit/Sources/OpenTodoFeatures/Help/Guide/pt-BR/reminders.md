<!-- keywords: notificação, alerta, adiar, localização, chegar, sair, local, indicador, push, cerca geográfica, lembrete, relevante, foco, conta criptografada -->

# Receber lembretes

O Dayline mostra os lembretes das suas tarefas como notificações. No iPhone, ele também pode lembrar você em um local. Os dois ficam desativados até você ativá-los.

## Lembretes em um horário

1. No app web do OpenTodo, adicione um lembrete à tarefa ou defina seus lembretes padrão. No Dayline, não é possível adicionar nem alterar manualmente lembretes definidos para um horário.
2. No Dayline, abra **Ajustes** › **Notificações** e ative **Lembretes**.
3. Permita as notificações quando o sistema perguntar.

Depois que seus lembretes padrão são sincronizados, o Dayline adiciona o lembrete correspondente quando você cria uma tarefa com data ou define uma data para uma tarefa pela primeira vez. Há um padrão para datas com horário e outro para datas sem horário. Os lembretes que você já criou não mudam.

O Dayline agenda os lembretes dos próximos sete dias toda vez que sincroniza. A partir de uma notificação, você pode concluir a tarefa ou ser lembrado de novo mais tarde.

Adiar o alerta não altera a tarefa. Se a opção **Mover para Amanhã** estiver disponível, confirme para mudar a data de vencimento e manter a hora.

Desative **Mostrar títulos das tarefas** se outras pessoas puderem ver a sua tela. As notificações então dizem só que há um lembrete e quando a tarefa vence. As notificações sobre tarefas compartilhadas dizem só “Uma tarefa compartilhada”.

## Lembretes durante um Foco

Com **Notificações relevantes**, os lembretes em um horário que você definiu podem chegar na hora, mesmo durante um Foco. A opção fica em **Ajustes** › **Notificações**. Ela vem desativada, vale só para este dispositivo e só pode ser alterada enquanto **Lembretes** está ativado.

- Ela vale para lembretes em um horário fixo e para os que dependem de uma data de vencimento com horário.
- Se você escolher **Adiar 10 min** ou **Adiar 1 Hora** em um lembrete desses, ele continua relevante.
- **Amanhã de Manhã**, lembretes de tarefas sem horário, lembretes de prazo, lembretes em um local e notificações sobre tarefas compartilhadas sempre seguem o seu Foco.

Se essas notificações estiverem desativadas para o Dayline nos ajustes do sistema, a opção não tem efeito.

## Lembretes em um local

1. No iPhone ou iPad, abra **Ajustes** › **Notificações** e ative **Neste dispositivo** em **Lembretes por Localização**.
2. Permita o acesso à localização e escolha *Sempre*. Com menos que isso, nada pode ser monitorado enquanto o Dayline está fechado.
3. Abra uma tarefa, selecione o sinal de mais e escolha **Onde** para adicionar o local.
4. Adicione um **Lembrete** da mesma forma e escolha **Ao chegar** ou **Ao sair**.

Você também pode configurar esses lembretes no Mac. Eles disparam no seu iPhone.

## Lembretes de vários servidores

Se você usa vários servidores, os lembretes em um horário, inclusive os adiados, podem vir de todos eles, não só do selecionado.

- O servidor selecionado é sincronizado como sempre. Para os lembretes, o Dayline sincroniza os outros quando você o abre e quando o sistema permite que ele atualize em segundo plano, mas não o tempo todo. Nesse momento, as alterações pendentes desses servidores também podem ser enviadas. Isso vale só para contas sem criptografia com a sessão ainda iniciada.
- Quando você abre um lembrete, o Dayline muda para o servidor dele. Um trabalho não salvo pode impedir isso, e uma conta criptografada precisa ser desbloqueada antes de a tarefa abrir. **Concluir** e adiar funcionam sem trocar de servidor.
- O sistema guarda no máximo 64 notificações agendadas para o Dayline. Os lembretes de todos os servidores, inclusive os adiados, compartilham esse limite. Os mais distantes entram quando há espaço.
- As notificações sobre tarefas compartilhadas, os lembretes em um local e o número no ícone do app vêm só do servidor selecionado.

## Contas criptografadas

Se a sua conta usa criptografia de ponta a ponta, desbloqueie-a sempre que abrir o Dayline. Depois disso, você recebe lembretes, pode adiá-los e vê o número no ícone do app. Algumas coisas são diferentes:

- As notificações nunca mostram título, projeto, data de vencimento, comentário ou nome, mesmo com **Mostrar títulos das tarefas** ativado. Um lembrete mostra só o próprio horário.
- Até você desbloquear a conta, nenhum lembrete novo é programado e o ícone do app não mostra número. Os lembretes já programados ainda podem chegar, mesmo que você já tenha concluído a tarefa em outro dispositivo. **Concluir** em uma notificação não muda nada até você desbloquear a conta.
- Enquanto outro servidor está selecionado, a sua conta criptografada continua bloqueada. Os lembretes agendados após um desbloqueio anterior ainda podem chegar, sem detalhes da tarefa. Eles podem permanecer até você desbloquear a conta de novo e o Dayline verificá-los.
- Nas tarefas de projetos compartilhados, a notificação não oferece **Concluir**, porque o Dayline pergunta antes de enviar algo aos membros. Conclua essas tarefas no app.
- Você pode alterar datas e prazos no Dayline. Os lembretes que dependem deles mudam junto.
- Os lembretes em um local não disparam, mesmo que uma tarefa tenha um. Caso contrário, o sistema guardaria as coordenadas dos seus locais.

## O número no ícone do app

Em **Ajustes** › **Notificações**, ative **Contagem de Hoje no ícone do app**, ou **Contagem de Hoje no Dock** no Mac. Ele conta as tarefas de **Hoje**, incluindo as atrasadas.

Nenhuma notificação? Veja [Resolver notificações ausentes](fix-notifications.md).
