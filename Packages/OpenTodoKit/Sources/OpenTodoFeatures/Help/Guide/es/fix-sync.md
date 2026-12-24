<!-- keywords: no sincroniza, problema de sincronización, atascado, tareas que faltan, cambio rechazado, error, reintentar, datos antiguos, fallido, cambios sin sincronizar, descartar cambios, servidor restaurado, copia de seguridad, proyecto compartido desaparecido, proyecto protegido -->

# Soluciona problemas de sincronización

Cuando algo no se sincroniza, Dayline muestra un mensaje encima de tu lista. Empieza por el estado en los ajustes.

## Comprueba el estado

1. Abre **Ajustes** › **Sincronización**.
2. Mira **Estado** y **Último problema**.
3. Elige **Sincronizar ahora**.

| Estado | Qué hacer |
| --- | --- |
| **Sin conexión** | Conéctate a internet. Tus cambios se conservan. |
| **Servidor no accesible** | Comprueba si OpenTodo se abre en tu navegador. Dayline sigue intentándolo. |
| **Esperando el inicio de sesión** | [Vuelve a iniciar sesión](fix-sign-in.md). |
| **No sincronizado** | Elige **Reintentar cambios fallidos**. |

## La versión del servidor es demasiado antigua

Dayline vuelve a comprobar la versión de OpenTodo cuando te reconectas. Si el servidor indica una versión anterior a la 1.6.0, tus cambios pendientes se quedan en este dispositivo. Pide al propietario del servidor que actualice OpenTodo y después elige **Reintentar** en el mensaje o **Sincronizar ahora** en Ajustes.

## Cambio de nombre sin sincronizar

Si un proyecto, una sección o una etiqueta tiene ahora un nombre cifrado, Dayline conserva el nombre del servidor. Elige **Mostrar…** y después **Copiar nombre**. Puedes pegar tu cambio en la app web de OpenTodo desbloqueada.

## El servidor rechazó un cambio

Puede ocurrir cuando ha cambiado tu rol en un proyecto compartido. Abre el mensaje para comparar tu cambio con la versión del servidor. Copia lo que necesites y después elige **Mantener la versión del servidor…**.

## La sincronización cifrada está en pausa

Esto afecta a las cuentas con cifrado de extremo a extremo. Si Dayline no puede enviar un cambio, deja de enviar los cambios de toda la cuenta y abajo aparece **Sincronización cifrada en pausa**. Tus cambios se quedan en este dispositivo. Si la causa es un cambio anterior que la sincronización cifrada no admite, Dayline aún puede recibir cambios del servidor. Con otras causas, no siempre es posible.

1. Lee el motivo en el mensaje. Si se trata del acceso al proyecto, comprueba tu rol en la app web de OpenTodo. Si un cambio es demasiado grande, acorta el título o las notas de la tarea.
2. Elige **Reintentar**.
3. Si aún aparece **Revisar cambio sin sincronizar**, selecciónalo. Para leer el resto de un texto largo, elige **Mostrar texto completo**. Con **Copiar texto** copias el texto completo solo en este dispositivo.
4. En la revisión, elige **Cancelar** para conservar el cambio o **Descartar cambio** para restaurar el último valor sincronizado. Descartarlo no se puede deshacer y no retira una versión ya compartida.

Si el mensaje ofrece en su lugar **Revisar cambios sin sincronizar**, sigue los pasos de la sección siguiente. No todos los cambios se pueden revisar. Si la sincronización sigue en pausa, [obtén ayuda](get-support.md) antes de cerrar sesión o eliminar la app.

En estas cuentas también se sincronizan los comentarios, las repeticiones y los recordatorios. Lo mismo ocurre con **Mostrar tareas asignadas a otras personas**, **Completar subtareas con la tarea principal** y el orden manual de **Hoy** y **Próximo**. Algunos cambios todavía no se admiten, sobre todo en proyectos compartidos. Dayline no los guarda. Hazlos en la app web de OpenTodo. Consulta [Trabaja en proyectos compartidos](shared-projects.md) y [Repite una tarea](repeating-tasks.md).

## Cambios sin sincronizar que van juntos

Algunos cambios solo se pueden descartar juntos, por ejemplo, una tarea que creaste sin conexión y sus subtareas. En ese caso, el mensaje ofrece **Revisar cambios sin sincronizar**.

1. Elige **Revisar cambios sin sincronizar**. La revisión muestra cada cambio completo y el valor que volverá a tener cada campo. **Mostrar texto completo** abre un texto largo.
2. Elige **Copiar todos los cambios** y pega el texto en un lugar seguro. La copia se queda en este dispositivo y no pasa a tus otros dispositivos. Si la revisión se cierra al cambiar de app, vuelve a abrirla. No se pierde nada.
3. Elige **Descartar todos los cambios** y confirma. Para conservar los cambios, elige **Cancelar**.

Dayline descarta todos estos cambios o ninguno. Si algo ha cambiado en ellos desde que abriste la revisión, no se descarta nada. Una tarea de la revisión que solo existe en este dispositivo se elimina. Descartar no se puede deshacer y solo cambia este dispositivo. No elimina nada que ya se haya compartido. Después, Dayline vuelve a sincronizar y puede ofrecer más cambios para revisar.

Desde la revisión no puedes enviar ni aprobar nada, y Dayline nunca aprueba un cambio por ti. Si un cambio en un proyecto compartido ya no está aprobado, cópialo, descártalo y vuelve a introducirlo. Dayline te pregunta antes de compartirlo.

## Proyectos compartidos tras restaurar el servidor

Cuando un servidor se restaura desde una copia de seguridad, tu cuenta puede perder el acceso a proyectos que otras personas compartieron contigo. Dayline elimina entonces esos proyectos de este dispositivo. Encima de tus listas aparece el mensaje: **Se han eliminado proyectos compartidos de este dispositivo.**

El mensaje no indica qué proyectos son. Si aún los necesitas, pide acceso al propietario del proyecto o al de tu servidor. **Descartar** solo oculta el mensaje y no recupera los proyectos. Cuando vuelvas a tener acceso, aparecerán tras la siguiente sincronización. Si pierdes el acceso por otro motivo, los proyectos desaparecen sin este mensaje.

Con los proyectos que eran tuyos y compartiste es distinto. Si, tras la restauración, Dayline no puede confirmar que un proyecto siga siendo tuyo, el mensaje dice: **Hay proyectos compartidos protegidos en este dispositivo.** Dayline conserva el proyecto en este dispositivo sin enviar ni eliminar nada de él, incluso después de elegir **Descartar**. No puedes volver a enviarlo al servidor por tu cuenta. Si el servidor confirma que el proyecto es tuyo, no aparece ningún mensaje.

Si ocurren ambas cosas, el mensaje dice: **Algunos proyectos compartidos siguen protegidos en este dispositivo y otros se han eliminado.** No cierres sesión ni elimines la app mientras haya un proyecto protegido. Perderías la copia de este dispositivo.

## Falta una tarea en un dispositivo

- Sincroniza ambos dispositivos, primero aquel en el que hiciste el cambio.
- Comprueba que ambos usan la misma cuenta y tienen abierto el mismo espacio de trabajo.
- Mira en **Completadas** y en la **Papelera**.

## Los cambios llegan tarde

**Actualizaciones en directo** debería decir **Conectado** mientras Dayline está abierta. Si no, Dayline comprueba cada 30 segundos. Algunos proxies delante de un servidor impiden las actualizaciones en directo.

> [!IMPORTANT]
> No elimines la app ni cierres sesión para arreglar un problema de sincronización mientras haya cambios pendientes. Los perderías.
