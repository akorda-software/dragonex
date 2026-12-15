# Dragonex

Un **director de juego por IA compatible con 5e**. Creas una partida, eliges un escenario
y uno o varios personajes (humanos o IA) viven una aventura narrada y arbitrada
por un LLM. El modelo **solo narra**: cada tirada, ataque, daño y salvación se
resuelve por herramientas que aplican las reglas 5e — así el DM no miente con
números.

- **Stack**: Elixir 1.20 · Phoenix LiveView · Postgres ·
  [`exagent`](https://hex.pm/packages/exagent) (3.2.1, framework de agentes) ·
  [`dic_ex`](https://hex.pm/packages/dic_ex) (0.5.1, dados 2D/3D con cubilete manual).
- **Modelo DM**: `claude-haiku-5-5` vía Anthropic por defecto (en producción,
  con respaldo automático en OpenRouter si también configuras
  `OPENROUTER_API_KEY`); configurable por variables de entorno (Anthropic,
  OpenRouter u OpenCode Zen/Go, ver `.env.dev.example` y `lib/dragonex/models.ex`)
  o con clave propia por jugador en `/cuenta`.
- Interfaz y partidas en español e inglés.

## Arranque rápido (dev)

Desde la raíz del clon, prepara las dos dependencias de desarrollo y arranca
Postgres y Phoenix con Docker Compose 2.24 o posterior.

```sh
git clone --branch v3.2.1 https://github.com/akorda-software/exagent.git ../exAgent
git clone --branch v0.5.1 https://github.com/akorda-software/dic_ex.git ../dic_ex
cp .env.dev.example .env.dev
docker compose --env-file .env.dev -f compose.dev.yml up -d --build
```

Abre http://localhost:4035. Compose crea un volumen propio para la base,
aplica las migraciones y publica Postgres en 127.0.0.1:5455. Puedes cambiar los
puertos con APP_HOST_PORT y POSTGRES_HOST_PORT en .env.dev.

Necesitas `ANTHROPIC_API_KEY` en `.env.dev` para que el DM narre de verdad
(por defecto con `claude-haiku-5-5`; `DRAGONEX_PROVIDER=openrouter|opencode`
cambia a esas pasarelas con su clave). Sin clave, los turnos usan el
`TestModel` determinista y no
consumen créditos.

### Dependencias: checkouts hermanos o Hex

Desarrollo resuelve las dependencias desde los dos checkouts anteriores.
Si ya los tienes en otra carpeta, indica su directorio padre mediante
`DRAGONEX_DEPS_ROOT`.

Las pruebas pueden usar en su lugar las versiones publicadas en Hex, fijadas en
`mix.hex.lock` (es lo que hace la CI):

```sh
MIX_ENV=test DRAGONEX_DEPS_SOURCE=hex MIX_DEPS_PATH=.hex_graph/deps \
  MIX_BUILD_PATH=.hex_graph/_build bin/dev test --seed 0
```

Producción usa siempre el grafo de Hex. Phoenix, LiveView y los dados sirven su
JavaScript desde los paquetes instalados; no hay build de frontend propio ni CDN.

## Comandos

```sh
MIX_ENV=test bin/dev ecto.create          # preparar dragonex_test una vez
MIX_ENV=test bin/dev ecto.migrate         # aplicar migraciones de pruebas
MIX_ENV=test bin/dev test                 # suite offline (sin claves ni red)
mix format                                # antes de commit
bin/dev dragonex.metrics --last 10        # fallos/latencia de partidas guardadas
bin/dev dragonex.playtest --games 3       # mesas reales sin UI (gasta tokens)
```

Las pruebas usan la base `dragonex_test`, separada de `DB_NAME`; `DB_TEST_NAME`
permite elegir otra. Las pruebas que llaman a un modelo real están excluidas por
defecto: `DRAGONEX_RUN_LIVE=1 ANTHROPIC_API_KEY=... mix test --include integration`.

### Presupuesto de las mesas

El servidor reserva crédito antes de cada intento que paga, incluidos resúmenes y reintentos. Los límites se configuran en céntimos de dólar con variables de entorno.

| Variable | Por defecto | Alcance |
|---|---:|---|
| `DRAGONEX_HOUSE_TABLE_CENTS` | 500 | Total de la partida durante toda su vida |
| `DRAGONEX_HOUSE_USER_DAILY_CENTS` | 200 | Total del creador entre sus mesas durante el día UTC |
| `DRAGONEX_HOUSE_REQUEST_CENTS` | 5 | Reserva por intento |

Una reserva requiere saldo en ambos límites. Un límite de cero desactiva el gasto de ese ámbito. Cuando el modelo comunica un precio completo, la estimación reemplaza la reserva y puede superarla. Si falta el precio se conserva la reserva. Las mesas con clave propia del jugador quedan fuera de estos límites. Las mesas históricas sin creador consumen su presupuesto por partida.

El DM y cada PC disponen por defecto de 12 pasos y 90 segundos por turno. El TurnMaster dispone de 3 pasos y 30 segundos. Se ajustan con `DRAGONEX_{DM,PC,TURNMASTER}_MAX_STEPS` y `DRAGONEX_{DM,PC,TURNMASTER}_DEADLINE_MS`. El informe `dragonex.metrics` muestra la latencia por petición, los tokens y la parte del coste y de la caché que el modelo ha permitido medir.

## Producción

Se construye con el `Dockerfile` (`mix release`). Variables obligatorias:
`DATABASE_URL`, `SECRET_KEY_BASE` (`mix phx.gen.secret`), `PHX_HOST` y
`ANTHROPIC_API_KEY` (el modelo de la casa, `claude-haiku-5-5`, se cambia con
`DRAGONEX_HOUSE_MODEL`; su pensamiento, con `DRAGONEX_ANTHROPIC_THINKING`, por
defecto `low`). Si también configuras `OPENROUTER_API_KEY`, el modo fijo activa
un respaldo automático en cadena (`DRAGONEX_HOUSE_FALLBACK_MODELS`, por defecto
`meta/muse-ember-1.1:free,meta/muse-ember-1.1,meta/muse-ember`; vacío lo
desactiva). `LIVE_VIEW_SIGNING_SALT` es opcional. Las claves de modelo que
guardan los jugadores se cifran con `SECRET_KEY_BASE`: rotarlo las invalida.

En producción, Google es el único método de alta y acceso por defecto. Configura
`GOOGLE_CLIENT_ID` y `GOOGLE_CLIENT_SECRET` y registra
`https://<PHX_HOST>/auth/google/callback` como URI de redirección en Google.
La primera vez que un jugador entra con Google, un correo verificado que coincida
con el de su cuenta de contraseña le da acceso a sus héroes y partidas. A partir
de ahí, Dragonex reconoce la cuenta por su identificador de Google. Al actualizar
al modo solo Google, las sesiones antiguas deben volver a identificarse.

Para instalaciones sin Google, configura `DRAGONEX_PASSWORD_ACCOUNTS=true`
y reinicia la aplicación. Esta opción habilita el registro y acceso con
contraseña y vuelve a admitir las contraseñas existentes. Si también configuras
Google, los jugadores con cuenta local deben entrar con su contraseña y
confirmarla en **Tu cuenta** para vincular un correo verificado coincidente.
En desarrollo y pruebas, las cuentas con contraseña están habilitadas por defecto.

En producción, solo el proxy TLS debe alcanzar el puerto HTTP interno. El proxy
debe reemplazar `X-Forwarded-Proto` por el esquema real. Para aplicar límites
por IP de jugador, configura `TRUSTED_PROXY_IPS` con las direcciones IP o los rangos
CIDR de los proxies (por ejemplo, la subred de la red overlay de Swarm),
separados por comas. Estos deben añadir la IP del cliente a
`X-Forwarded-For`. Sin esa lista se usa la IP de la conexión. Los contadores de
intentos de acceso y de operaciones de IA se mantienen por nodo y caducan
automáticamente.

## Integración continua

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) ejecuta en cada push y
pull request, con el grafo de `mix.hex.lock` y Postgres 17: formato,
compilación sin warnings, `mix hex.audit`, migraciones y la suite offline.

## Estructura

```
lib/dragonex/         dominio + motor: Rules, World, Actions, Tools, DM, PCAgent,
                      TurnMaster, Game (GenServer), Games (DB), Heroes, Accounts
lib/dragonex_web/     Phoenix: LiveViews (Game, Hero, CustomContent), router, auth
priv/repo/migrations  migraciones versionadas
priv/srd/             spells.es.json (generado por scripts/import_srd_spells.py)
test/                 suite determinista (TestModel, dados con semilla)
```

## Principios del diseño

- **El motor es la fuente de verdad**: la IA no calcula resultados; las reglas
  viven en `Rules`/`Actions`/`World` y `Tools` las expone al modelo.
- **Un solo escritor**: el estado de la partida solo se modifica a través del
  proceso `Game`; la LiveView nunca escribe en la base de datos.
- **Sanitización determinista**: todo texto del modelo que se guarda pasa por
  `Text.scrub`.

## Licencia

Código bajo licencia [MIT](LICENSE). Incluye material del SRD 5.1 (CC BY 4.0) y
fuentes con licencia SIL OFL 1.1: ver [NOTICE.md](NOTICE.md).
