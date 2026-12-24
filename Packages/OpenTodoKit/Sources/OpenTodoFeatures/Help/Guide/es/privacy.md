<!-- keywords: datos, rastreo, análisis, seguridad, ubicación, calendario, cifrado, rgpd, privacidad, quién puede ver, frase de contraseña, clave de recuperación, cuenta cifrada -->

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

Con varias cuentas, el menú Compartir tiene que saber dónde puede guardar. Para ello, Dayline conserva los nombres de tus cuentas no cifradas, sus espacios de trabajo y **Por omisión para tareas nuevas** en una carpeta de este dispositivo que solo pueden leer Dayline y sus extensiones. Cuando Siri pregunta a qué Entrada te refieres, también recibe esos nombres. Las cuentas cifradas nunca se nombran en ninguno de los dos casos.

Una tarea que añadas con Siri o Atajos también puede quedar en espera en esta carpeta. Ocurre si su cuenta no está abierta y Dayline no puede confirmar a tiempo con el servidor que el espacio de trabajo sigue existiendo. El título de la tarea y su fecha, si la tiene, permanecen ahí sin cifrar hasta que la tarea se añada a la cuenta o cierres sesión en esa cuenta.

## Cuentas cifradas

Si tu cuenta usa cifrado de extremo a extremo, Dayline solo muestra tus tareas después de desbloquearla. Una nueva sesión empieza, por ejemplo, cuando sales de Dayline y vuelves a abrirlo o cuando cambias de servidor. Dayline no guarda tu frase de contraseña ni tu clave de recuperación.

- Dayline reconoce una cuenta cifrada al iniciar sesión. La desbloqueas en este dispositivo en cada nueva sesión con la frase de contraseña o la clave de recuperación de la app web de OpenTodo.
- Los títulos, notas y nombres personales se cifran en el dispositivo antes de sincronizarse.
- Los proyectos compartidos siguen en texto sin cifrar. Dayline pregunta antes de que el contenido personal pase a un proyecto compartido y retiene los cambios que no puede enviar de forma segura.
- Dayline no pasa texto de tus tareas a los widgets ni a Spotlight, así que allí no se guarda, se indexa ni se previsualiza nada. El widget **Hoy** solo recibe el número de tareas de Hoy después de que desbloquees la cuenta. Ese número puede quedarse allí hasta que termine tu día, aunque Dayline esté cerrado. Cuando guardas desde otra app, la nueva tarea se queda cifrada en este dispositivo hasta que Dayline pueda añadirla a la cuenta desbloqueada. Al cerrar sesión se eliminan las tareas en espera. Las notificaciones nunca nombran una tarea. El reconocimiento del Añadido rápido en el servidor y la búsqueda de direcciones están desactivados, y los recordatorios en un lugar no llegan.
- Con la cuenta desbloqueada, la búsqueda de Dayline también encuentra títulos y notas cifrados. Entonces también funcionan Siri, Atajos, la Entrada rápida del Mac y el Apple Watch, aunque no con todas las tareas. El reloj no guarda las tareas que muestra. Lo que dictas, le dices a Siri o pones en un atajo pasa por el sistema antes de que Dayline pueda cifrarlo. Al compartir, **Copiar texto** deja el texto sin cifrar en el portapapeles. Otras apps pueden leerlo allí hasta que copies otra cosa. Los borradores nuevos del Añadido rápido se guardan solo en la memoria y se pierden cuando termina la sesión.
- Activar el cifrado, pasar a él las tareas existentes y cambiar la frase de contraseña o la clave de recuperación se sigue haciendo en la app web.

## Límites de las cuentas cifradas

Estos límites se mantienen después de desbloquear la cuenta:

- Los widgets solo muestran un número. Tus tareas no aparecen en Spotlight y los recordatorios en un lugar no se activan.
- La cuenta nunca aparece en **Listas combinadas** y no se puede elegir en **Por omisión para tareas nuevas**.
- Si un cambio en el propio proyecto compartido afecta también a otros proyectos, usa la app web de OpenTodo, por ejemplo para archivar un proyecto con subproyectos activos. Si tienes conexión, sí puedes mover una tarea [directamente a otro proyecto compartido](shared-projects.md).
- Para completar u omitir una tarea personal [que se repite](repeating-tasks.md) y tiene un lugar, usa la app web de OpenTodo.

## Deja el texto del Añadido rápido en el dispositivo

De forma predeterminada, Dayline reconoce fechas, prioridades y proyectos en este dispositivo. Si activaste el reconocimiento del servidor, desactiva **Usar el reconocimiento del servidor** en **Ajustes** › **Añadido rápido**. Así, tu texto solo se envía cuando guardas la tarea. **Reconocer fechas, prioridades y #proyectos** puede seguir activado.

## Otras ocasiones en que se entrega algo

- **Abrir en Mapas** pasa ese único lugar a Mapas de Apple.
- **Informar de un problema** abre GitHub en tu navegador con la versión de la app, el tipo de dispositivo y la versión del sistema ya rellenados.
- **Copiar diagnóstico** copia datos técnicos para que los pegues. No contienen texto de tareas, tokens ni la dirección del servidor.

Los enlaces a otras apps en las notas, los comentarios y el origen de las tareas solo se abren si has permitido la app. La lista **Enlaces a otras apps**, en **Ajustes** › **Privacidad**, está vacía al principio y se sincroniza con tu cuenta. Antes de abrir un enlace, Dayline muestra la dirección completa y te pregunta. Puedes desactivar esta pregunta para una app en este dispositivo. Para que Dayline vuelva a preguntar, activa **Preguntar antes de abrir en este dispositivo**. Si quitas una app de la lista, sus enlaces vuelven a ser texto en todos tus dispositivos.

Encontrarás el mismo resumen en **Ajustes** › **Privacidad**, con un enlace a la [política de privacidad](https://dayline-todo.app/privacy). Esta ayuda forma parte de la app y funciona sin conexión.
