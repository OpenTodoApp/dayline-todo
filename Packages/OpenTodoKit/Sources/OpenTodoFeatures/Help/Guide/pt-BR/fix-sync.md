<!-- keywords: não sincroniza, problema de sincronização, travado, tarefas ausentes, alteração recusada, erro, tentar novamente, dados antigos, falha -->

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
3. Se **Revisar alteração não sincronizada** ainda aparecer, copie primeiro o texto completo da tarefa. A revisão pode mostrar só o começo.
4. Na revisão, escolha **Cancelar** para manter a alteração ou **Descartar alteração** para restaurar o último valor sincronizado. O descarte não pode ser desfeito e não retira uma versão que já foi compartilhada.

Nem toda alteração pode ser revisada. Se a sincronização continuar pausada, [obtenha suporte](get-support.md) antes de sair da conta ou apagar o app.

Nessas contas, alguns controles não aparecem ou ficam desativados porque a sincronização criptografada ainda não é compatível com eles. Use o app web do OpenTodo para escrever comentários, alterar lembretes, definir repetições e concluir ou pular tarefas que se repetem. No Dayline, você também não pode alterar **Mostrar tarefas atribuídas a outras pessoas**, **Concluir subtarefas com a tarefa principal** nem a ordem manual de **Hoje** e **Próximas**.

## Uma tarefa falta em um dispositivo

- Sincronize os dois dispositivos, primeiro aquele em que você fez a alteração.
- Verifique se os dois usam a mesma conta e o mesmo **Espaço de trabalho**.
- Procure em **Concluídas** e na **Lixeira**.

## As alterações chegam atrasadas

**Atualizações ao vivo** deve dizer **Conectado** enquanto o Dayline está aberto. Se não disser, o Dayline verifica a cada 30 segundos. Alguns proxies na frente de um servidor impedem as atualizações ao vivo.

> [!IMPORTANT]
> Não apague o app nem saia da conta para resolver um problema de sincronização enquanto há alterações aguardando. Você as perderia.
