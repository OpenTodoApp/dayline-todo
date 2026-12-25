<!-- keywords: não sincroniza, problema de sincronização, travado, tarefas ausentes, alteração recusada, erro, tentar novamente, dados antigos, falha, alterações não sincronizadas, descartar alterações, servidor restaurado, backup, projeto compartilhado sumiu, projeto protegido -->

# Resolver problemas de sincronização

Quando algo não foi sincronizado, o Dayline mostra uma mensagem acima da lista. Comece pelo status nos ajustes.

## Verifique o status

1. Abra **Ajustes** › **Sincronização**.
2. Veja **Status** e **Último problema**.
3. Escolha **Sincronizar Agora**.

| Status | O que fazer |
| --- | --- |
| **Offline** | Conecte-se à internet. As suas alterações são mantidas. |
| **Servidor inacessível** | Verifique se o OpenTodo abre no navegador. O Dayline continua tentando. |
| **Aguardando login** | [Inicie sessão de novo](fix-sign-in.md). |
| **Não sincronizado** | Escolha **Repetir Alterações com Falha**. |

## A versão do servidor é antiga demais

O Dayline verifica a versão do OpenTodo de novo quando você se reconecta. Se o servidor informar uma versão anterior à 1.6.0, as alterações pendentes ficam neste dispositivo. Peça ao responsável pelo servidor para atualizar o OpenTodo e escolha **Tentar Novamente** na mensagem ou **Sincronizar Agora** nos Ajustes.

## Alteração de nome não sincronizada

Se um projeto, uma seção ou uma etiqueta agora tem um nome criptografado, o Dayline mantém o nome do servidor. Escolha **Mostrar…** e depois **Copiar Nome**. Você pode colar a sua alteração no app web do OpenTodo desbloqueado.

## O servidor recusou uma alteração

Isso pode acontecer quando a sua função em um projeto compartilhado mudou. Abra a mensagem para comparar a sua alteração com a versão do servidor. Copie o que precisar e escolha **Manter a Versão do Servidor…**.

## A sincronização criptografada está pausada

Isso vale para contas com criptografia de ponta a ponta. Se o Dayline não consegue enviar uma alteração, ele para de enviar as alterações da conta inteira e **Sincronização criptografada pausada** aparece na parte de baixo. As suas alterações ficam neste dispositivo. Se a causa for uma alteração antiga que a sincronização criptografada não suporta, o Dayline ainda pode receber alterações do servidor. Com outras causas, isso nem sempre é possível.

1. Leia o motivo na mensagem. Se for sobre o acesso ao projeto, verifique a sua função no app web do OpenTodo. Se uma alteração for grande demais, encurte o título ou as notas da tarefa.
2. Escolha **Tentar Novamente**.
3. Se **Revisar alteração não sincronizada** ainda aparecer, selecione essa opção. Para ler o restante de um texto longo, escolha **Mostrar texto completo**. Com **Copiar Texto**, você copia o texto inteiro apenas neste dispositivo.
4. Na revisão, escolha **Cancelar** para manter a alteração ou **Descartar alteração** para restaurar o último valor sincronizado. O descarte não pode ser desfeito e não retira uma versão que já foi compartilhada.

Se, em vez disso, a mensagem oferecer **Revisar alterações não sincronizadas**, siga os passos da próxima seção. Nem toda alteração pode ser revisada. Se a sincronização continuar pausada, [obtenha suporte](get-support.md) antes de sair da conta ou apagar o app.

Nessas contas, os comentários, as repetições e os lembretes também são sincronizados. O mesmo vale para **Mostrar tarefas atribuídas a outras pessoas**, **Concluir subtarefas com a tarefa principal** e a ordem manual de **Hoje** e **Próximas**. Algumas alterações ainda não são compatíveis, principalmente em projetos compartilhados. O Dayline não as salva. Faça-as no app web do OpenTodo. Veja [Trabalhar em projetos compartilhados](shared-projects.md) e [Repetir uma tarefa](repeating-tasks.md).

## Alterações não sincronizadas ligadas entre si

Algumas alterações só podem ser descartadas juntas, por exemplo, uma tarefa criada offline e as subtarefas dela. Nesse caso, a mensagem oferece **Revisar alterações não sincronizadas**.

1. Escolha **Revisar alterações não sincronizadas**. A revisão mostra cada alteração por inteiro e o valor que cada campo voltará a ter. **Mostrar texto completo** abre um texto longo.
2. Escolha **Copiar todas as alterações** e cole o texto em um lugar seguro. A cópia fica neste dispositivo e não passa para os seus outros dispositivos. Se a revisão fechar quando você trocar de app, abra-a novamente. Nada se perde.
3. Escolha **Descartar todas as alterações** e confirme. Para manter as alterações, escolha **Cancelar**.

O Dayline descarta todas essas alterações ou nenhuma. Se algo mudou nelas desde que você abriu a revisão, nada é descartado. Uma tarefa da revisão que só existe neste dispositivo é removida. O descarte não pode ser desfeito e muda apenas este dispositivo. Nada que já foi compartilhado é removido. Depois, o Dayline sincroniza de novo e pode oferecer mais alterações para revisar.

Na revisão, você não pode enviar nem aprovar nada, e o Dayline nunca aprova uma alteração por você. Se uma alteração em um projeto compartilhado não estiver mais aprovada, copie-a, descarte-a e digite-a novamente. O Dayline pergunta antes de compartilhá-la.

## Projetos compartilhados após a restauração do servidor

Quando um servidor é restaurado de um backup, a sua conta pode perder o acesso a projetos que outras pessoas compartilharam com você. O Dayline então remove esses projetos deste dispositivo. Acima das suas listas, aparece a mensagem: **Projetos compartilhados foram removidos deste dispositivo.**

A mensagem não diz quais são os projetos. Se ainda precisar deles, peça acesso ao proprietário do projeto ou do seu servidor. **Ignorar** apenas oculta a mensagem e não traz os projetos de volta. Quando você tiver acesso de novo, eles aparecerão após a próxima sincronização. Se você perder o acesso por outro motivo, os projetos somem sem essa mensagem.

Com projetos que eram seus e que você compartilhou é diferente. Se, após a restauração, o Dayline não conseguir confirmar que um projeto ainda é seu, a mensagem diz: **Projetos compartilhados continuam protegidos neste dispositivo.** O Dayline mantém o projeto neste dispositivo sem enviar nem apagar nada dele, mesmo depois que você escolher **Ignorar**. Você não pode enviá-lo novamente ao servidor por conta própria. Se o servidor confirmar que o projeto é seu, nenhuma mensagem aparece.

Se as duas coisas acontecerem, a mensagem diz: **Alguns projetos compartilhados continuam protegidos neste dispositivo, outros foram removidos.** Não saia da conta nem apague o app enquanto houver um projeto protegido. Você perderia a cópia neste dispositivo.

## Uma tarefa falta em um dispositivo

- Sincronize os dois dispositivos, primeiro aquele em que você fez a alteração.
- Verifique se os dois usam a mesma conta e estão com o mesmo espaço de trabalho aberto.
- Procure em **Concluídas** e na **Lixeira**.

## As alterações chegam atrasadas

**Atualizações ao vivo** deve dizer **Conectado** enquanto o Dayline está aberto. Se não disser, o Dayline verifica a cada 30 segundos. Alguns proxies na frente de um servidor impedem as atualizações ao vivo.

> [!IMPORTANT]
> Não apague o app nem saia da conta para resolver um problema de sincronização enquanto há alterações aguardando. Você as perderia.
