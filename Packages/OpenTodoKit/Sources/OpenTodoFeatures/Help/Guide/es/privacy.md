<!-- keywords: datos, rastreo, análisis, seguridad, ubicación, calendario, cifrado, rgpd, privacidad, quién puede ver -->

# Qué sale de tu dispositivo

Dayline se comunica con el servidor que conectas y con ningún servicio propio. No hay cuenta de Dayline, ni publicidad, ni analíticas.

## Dónde están tus datos

| Datos | Adónde van |
| --- | --- |
| Tareas, proyectos y comentarios | Tu servidor y este dispositivo |
| Lo que buscas | Se queda en este dispositivo |
| El texto del Añadido rápido mientras escribes | En este dispositivo por defecto. Solo se envía al servidor si activas el reconocimiento del servidor. |
| La búsqueda de direcciones | Tu servidor y su proveedor de mapas |
| Tu posición | Se queda en este dispositivo |
| Los eventos del calendario | Se quedan en este dispositivo |
| Los datos de inicio de sesión | El llavero de este dispositivo y tu servidor |

Si tu servidor está detrás de Cloudflare, la conexión pasa por Cloudflare. Quien gestiona tu servidor puede tener acceso a lo que se guarda en él.

## Cuentas cifradas en la versión 1.0

Dayline no puede descifrar el texto cifrado. Muestra un marcador en lugar de los títulos de tareas, notas, nombres de proyectos, nombres de secciones y nombres de etiquetas protegidos. Aun así, puedes cambiar una fecha de vencimiento o completar una tarea si tienes permiso.

Dayline no cifra el texto nuevo con la clave de tu cuenta. Esto incluye el texto que añades sin conexión y sincronizas más tarde. Usa la app web de OpenTodo desbloqueada para el contenido personal, incluidas las copias y los movimientos entre proyectos compartidos y personales. Los proyectos compartidos usan texto sin cifrar. Si no sabes si el cifrado está activado, compruébalo en la app web antes de escribir texto.

## Cuentas cifradas en la versión 1.1

La versión 1.1 está en desarrollo y aún no se ha publicado. La sección anterior describe la versión 1.0. Lo previsto para la 1.1 aún puede cambiar:

- Dayline reconoce una cuenta cifrada al iniciar sesión. La desbloqueas en este dispositivo en cada nueva sesión con la frase de contraseña o la clave de recuperación de la app web de OpenTodo.
- Los títulos, notas y nombres personales se cifran en el dispositivo antes de sincronizarse.
- Los proyectos compartidos siguen en texto sin cifrar. Dayline pregunta antes de que el contenido personal pase a un proyecto compartido y retiene los cambios que no puede enviar de forma segura.
- Los widgets, Compartir, Spotlight, Siri, el Apple Watch y las notificaciones no muestran contenido de una cuenta cifrada, ni siquiera desbloqueada. El reconocimiento del Añadido rápido en el servidor y la búsqueda de direcciones están desactivados.
- Activar el cifrado, pasar a él las tareas existentes y cambiar la frase de contraseña o la clave de recuperación se sigue haciendo en la app web.

## Deja el texto del Añadido rápido en el dispositivo

Desactiva **Reconocer fechas, prioridades y #proyectos** en **Ajustes** › **Añadido rápido**. Así, tu texto solo se envía cuando guardas la tarea.

## Otras ocasiones en que se entrega algo

- **Abrir en Mapas** pasa ese único lugar a Mapas de Apple.
- **Informar de un problema** abre GitHub en tu navegador con la versión de la app, el tipo de dispositivo y la versión del sistema ya rellenados.
- **Copiar diagnóstico** copia datos técnicos para que los pegues. No contienen texto de tareas, tokens ni la dirección del servidor.

Encontrarás el mismo resumen en **Ajustes** › **Privacidad**, con un enlace a la [política de privacidad](https://dayline-todo.app/privacy). Esta ayuda forma parte de la app y funciona sin conexión.
