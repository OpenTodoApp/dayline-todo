<!-- keywords: iniciar sesión, acceso, login, token de api, cloudflare, url, dirección, cuenta, http, https, token de servicio, cerrar sesión, oidc, llave de acceso, passkey, proveedor de identidad, pocketid, keycloak, authentik, cambiar de servidor, añadir servidor, listas combinadas -->

# Conecta tu servidor

Necesitas dos cosas: la dirección con la que abres OpenTodo en un navegador y un token de API de la app web de OpenTodo.

Si usas cifrado de extremo a extremo, ten a mano la frase de contraseña o la clave de recuperación de la app web de OpenTodo. Dayline la pide tras iniciar sesión y en cada nueva sesión. En [Qué sale de tu dispositivo](privacy.md) se explica qué se cifra y qué no está disponible en las cuentas cifradas.

## Crea un token

1. Abre OpenTodo en tu navegador.
2. Ve a *Settings › Integrations › API tokens*.
3. Crea un token con *Full access* y cópialo. Un token de solo lectura no puede guardar tus cambios.

## Inicia sesión

1. En Dayline, elige **Conectar un servidor**.
2. Introduce la **Dirección del servidor**, por ejemplo `opentodo.example.com`, y elige **Continuar**.
3. Pega tu token en **Token de API** y elige **Iniciar sesión**.

> [!IMPORTANT]
> Dayline solo admite `http://` en redes locales. HTTP envía tu token y tus tareas sin cifrar. Usa HTTPS siempre que puedas. Con HTTP, comprueba la dirección en la pantalla del token y permite la conexión solo en una red de confianza. Si vuelves a la pantalla de la dirección, Dayline vuelve a preguntar.

A continuación, Dayline carga una copia de tus tareas en este dispositivo. Repite estos pasos en cada iPhone, iPad o Mac. El Apple Watch usa la cuenta seleccionada en tu iPhone.

## Si Cloudflare Access protege tu servidor

Dayline detecta la protección y te pregunta cómo superarla. **Continuar en el navegador** abre el inicio de sesión en tu navegador. Funciona con todos los métodos de inicio de sesión de tu servidor, como Google, GitHub, llaves de acceso o tu propio proveedor de identidad, por ejemplo PocketID, Authentik o Keycloak. **Iniciar sesión con código por correo** abre el inicio de sesión dentro de la app, con un PIN de un solo uso por correo electrónico. Con un token de servicio del propietario del servidor, elige **Usar token de servicio**. Después seguirás necesitando tu token de OpenTodo.

## Usa varios servidores

En el iPhone y el iPad, abre **Ajustes** › **Cuenta y servidor** y elige **Añadir servidor…**. En el Mac, elige *Archivo* › **Añadir servidor…**. Después, inicia sesión de la misma forma. Dayline abre enseguida el servidor nuevo.

Para cambiar, usa el menú con tus servidores. Consulta [Oriéntate en Dayline](find-your-way.md) para saber dónde está. Al cambiar de servidor, cambian todas las ventanas. Los cambios sin sincronizar siguen perteneciendo a su servidor. Se quedan en este dispositivo hasta que Dayline sincronice ese servidor, por ejemplo, cuando vuelvas a seleccionarlo.

Los recordatorios a una hora pueden llegar de todos tus servidores, sea cual sea el seleccionado. Si **Recordatorios** está activado y las notificaciones están permitidas, Dayline también sincroniza los demás servidores cuando la abres y cuando el sistema le permite actualizarse en segundo plano, pero no de forma continua. Esto solo se aplica a cuentas sin cifrado con la sesión aún iniciada. Consulta [Recibe recordatorios](reminders.md) para saber más.

En el menú con tus servidores, **Gestionar servidores…** abre **Ajustes** › **Cuenta y servidor** con todos ellos. Ahí puedes volver a iniciar sesión o dar a un servidor un nombre propio. Estos nombres se quedan en este dispositivo y no cambian nada en el servidor.

En **Listas combinadas** ves juntas las tareas de varios servidores. En el iPhone y el iPad, se abre desde ese mismo menú; en el Mac, desde **Favoritos** en la barra lateral o desde el menú *Visualización*. Necesitas al menos dos servidores, y la cuenta seleccionada no puede usar cifrado. Las cuentas cifradas nunca aparecen. Si un servidor requiere un nuevo inicio de sesión, sus tareas permanecen ocultas hasta que lo selecciones y vuelvas a iniciar sesión.

Elige una lista, como “Entrada” o “Próximo”, o busca una tarea. “Nueva vista” guarda una selección de espacios de trabajo con el nombre que quieras. Mientras esa vista está seleccionada, las listas y la búsqueda abarcan solo esos espacios de trabajo. Las vistas se quedan en este dispositivo.

Los servidores no seleccionados aparecen como “Copia local” con la hora de su última sincronización. “Actualizar” vuelve a leer esas copias, pero no contacta con los servidores. Al abrir una tarea de otro servidor, todas las ventanas cambian a ese servidor, que entonces se sincroniza.

Para añadir una tarea, elige “Nueva tarea” y luego un servidor y un espacio de trabajo. Si has configurado **Por omisión para tareas nuevas** en **Ajustes** › **Añadido rápido** o solo se muestra un espacio de trabajo, el Añadido rápido se abre directamente ahí. Al añadir en otro servidor también cambian todas las ventanas. Antes de escribir, comprueba el servidor y el espacio de trabajo en la parte superior. Solo puedes cambiarlos mientras el Añadido rápido está vacío.

## Cierra sesión

Para eliminar una cuenta, cambia a su servidor y deja que se sincronicen los cambios pendientes. Después, elige **Cerrar sesión…** en **Ajustes** › **Cuenta y servidor**. Con varios servidores, selecciona antes en la lista el que está abierto. Solo se eliminan esta cuenta y su copia en este dispositivo. Lo que ya está en el servidor se queda allí y tus demás servidores siguen conectados. Si hay cambios sin enviar, Dayline te avisa antes.

> [!IMPORTANT]
> Al cerrar sesión también se eliminan los proyectos que solo existan en este dispositivo. Tras restaurar el servidor, es posible que Dayline no pueda confirmar que un proyecto que era tuyo y compartiste siga siendo tuyo. En ese caso, lo conserva en este dispositivo sin enviar ni eliminar nada de él, incluso después de descartar el mensaje. Esta copia puede ser la única, aunque no haya cambios pendientes. Consulta [Soluciona problemas de sincronización](fix-sync.md).

Al cambiar entre servidores conectados, cada copia se queda en este dispositivo. En cambio, si vuelves a iniciar sesión con un token de otra cuenta y confirmas el cambio, esa cuenta sustituye a la actual. Dayline elimina entonces la copia de la cuenta sustituida, igual que al cerrar sesión.

¿No puedes iniciar sesión? Consulta [Soluciona problemas de inicio de sesión](fix-sign-in.md).
