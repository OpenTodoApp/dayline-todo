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

## Falta una tarea en un dispositivo

- Sincroniza ambos dispositivos, primero aquel en el que hiciste el cambio.
- Comprueba que ambos usan la misma cuenta y el mismo **Espacio de trabajo**.
- Mira en **Completadas** y en la **Papelera**.

## Los cambios llegan tarde

**Actualizaciones en directo** debería decir **Conectado** mientras Dayline está abierta. Si no, Dayline comprueba cada 30 segundos. Algunos proxies delante de un servidor impiden las actualizaciones en directo.

> [!IMPORTANT]
> No elimines la app ni cierres sesión para arreglar un problema de sincronización mientras haya cambios pendientes. Los perderías.
