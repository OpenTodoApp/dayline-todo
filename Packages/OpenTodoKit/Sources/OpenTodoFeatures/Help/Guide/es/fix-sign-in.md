<!-- keywords: error de inicio de sesión, token no válido, volver a iniciar sesión, caducado, inaccesible, cloudflare bloquea, sesión, 401, certificado, no funciona, oidc, llave de acceso, passkey, proveedor de identidad, pocketid, frase de contraseña, clave de recuperación, desbloquear, cuenta cifrada -->

# Soluciona problemas de inicio de sesión

La mayoría de los problemas vienen de la dirección, del token o de un inicio de sesión de Cloudflare caducado. Tus tareas y los cambios sin enviar se quedan en el dispositivo mientras lo solucionas.

## Dayline no encuentra el servidor

1. Abre la misma dirección en el navegador de este dispositivo.
2. Si tampoco carga ahí, el problema es el servidor o tu red.
3. Revisa la dirección en Dayline. Los servidores públicos necesitan `https://`.
4. Para un servidor en casa, conéctate a la red de tu casa y permite que Dayline use la red local en los ajustes del sistema.

## El token no funciona

Vuelve a copiar el token, sin espacios delante ni detrás. Si Dayline dice **Este token no puede sincronizar**, crea uno nuevo en la app web de OpenTodo con *Full access* para todos los espacios de trabajo.

## Dayline te pide que vuelvas a iniciar sesión

Con Cloudflare Access, tu sesión termina pasado un tiempo que fija el propietario del servidor. Elige **Iniciar sesión** en el mensaje y vuelve a entrar. Los cambios que hiciste mientras tanto se envían después.

Si usas varios servidores, un punto naranja en tu foto de cuenta o junto al nombre de la parte superior de la barra lateral puede indicar que otro servidor necesita que vuelvas a iniciar sesión. Abre ahí el menú y elige el servidor que muestra **Volver a iniciar sesión…**. Dayline cambia entonces a ese servidor y te pide que inicies sesión.

## Las llaves de acceso o tu propio proveedor no funcionan

Elige **Continuar en el navegador**. Funciona con todos los métodos de inicio de sesión de tu servidor. Las llaves de acceso y Google no funcionan en el inicio de sesión dentro de la app, así que un proveedor que inicia sesión con llaves de acceso, como PocketID, necesita el navegador. Puede que Cloudflare te pida después en el navegador que confirmes el inicio de sesión.

## La página del navegador se queda atascada

Vuelve a cargar la página en el navegador. También puedes cancelar y elegir **Iniciar sesión con código por correo**, que se queda dentro de la app. Google y las llaves de acceso solo funcionan en el navegador.

## Cloudflare bloquea la app

Si ves **Cloudflare está bloqueando la app**, solo el propietario del servidor puede solucionarlo. Necesita una regla que deje pasar la API de OpenTodo.

## Tu cuenta usa cifrado de extremo a extremo

Tras iniciar sesión, Dayline pide la frase de contraseña o la clave de recuperación de la app web de OpenTodo. Vuelve a pedirla en cada nueva sesión y necesita conexión con tu servidor para desbloquear la cuenta. Consulta [Qué sale de tu dispositivo](privacy.md).

Si cancelas, tus tareas permanecen ocultas. Elige **Desbloquear** para volver a intentarlo. Si en su lugar cierras sesión, pierdes los cambios que aún no se han sincronizado y los proyectos que solo existan en este dispositivo. Dayline no puede restablecer una frase de contraseña olvidada. Usa tu clave de recuperación o la app web.

Si el cifrado se activó después de iniciar sesión, o si usaste la cuenta con una versión anterior de Dayline, es posible que Dayline te pida volver a iniciar sesión. Elige **Iniciar sesión** en el mensaje. No cierres sesión antes, porque se perderían los cambios que aún no se han sincronizado y los proyectos que solo existan en este dispositivo. Nunca borres la app ni sus datos para saltarte el desbloqueo.

¿Sigues sin poder? [Obtén ayuda](get-support.md).
