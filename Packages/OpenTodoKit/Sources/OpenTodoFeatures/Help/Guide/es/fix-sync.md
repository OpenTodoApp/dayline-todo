<!-- keywords: no sincroniza, problema de sincronización, atascado, tareas que faltan, cambio rechazado, error, reintentar, datos antiguos, fallido -->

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
3. Si sigue apareciendo **Revisar cambio sin sincronizar**, copia primero el texto completo desde la tarea. Es posible que la revisión solo muestre el principio.
4. En la revisión, elige **Cancelar** para conservar el cambio o **Descartar cambio** para restaurar el último valor sincronizado. Descartarlo no se puede deshacer y no retira una versión ya compartida.

No todos los cambios se pueden revisar. Si la sincronización sigue en pausa, [obtén ayuda](get-support.md) antes de cerrar sesión o eliminar la app.

En estas cuentas faltan algunos controles o están desactivados porque la sincronización cifrada aún no los admite. Usa la app web de OpenTodo para escribir comentarios, cambiar recordatorios, definir repeticiones y completar u omitir tareas que se repiten. En Dayline tampoco puedes cambiar **Mostrar tareas asignadas a otras personas**, **Completar subtareas con la tarea principal** ni el orden manual de **Hoy** y **Próximo**.

## Falta una tarea en un dispositivo

- Sincroniza ambos dispositivos, primero aquel en el que hiciste el cambio.
- Comprueba que ambos usan la misma cuenta y el mismo **Espacio de trabajo**.
- Mira en **Completadas** y en la **Papelera**.

## Los cambios llegan tarde

**Actualizaciones en directo** debería decir **Conectado** mientras Dayline está abierta. Si no, Dayline comprueba cada 30 segundos. Algunos proxies delante de un servidor impiden las actualizaciones en directo.

> [!IMPORTANT]
> No elimines la app ni cierres sesión para arreglar un problema de sincronización mientras haya cambios pendientes. Los perderías.
