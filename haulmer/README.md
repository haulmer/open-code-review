# open-code-review en Haulmer

Fork de [alibaba/open-code-review](https://github.com/alibaba/open-code-review) (OCR) mantenido por el equipo Cloud.
El código de upstream no se modifica: todo lo propio de Haulmer vive en `haulmer/` y en
`.github/workflows/haulmer-upstream-sync.yml`.

OCR se usa en dos capas, con las mismas reglas:

| Capa | Dónde | Credencial | Qué bloquea |
|---|---|---|---|
| Desarrollo | Workstation del dev (CLI, hook pre-push, Claude Code) | Key **propia** del dev | El hook bloquea `critical`/`high` (se salta con `SKIP_OCR=1`) |
| CI/CD | Job `AI Code Review` de [cloud-quality-gates](https://github.com/haulmer/cloud-quality-gates) | Secreto `OCR_LLM_API_KEY` **del repo** | Según `ai_review_fail_on` y la variable `CONTINUE_ON_ERROR_AI_REVIEW` |

Las reglas de cada repo están en `.opencodereview/rule.json` y `.opencodereview/contexto.md`
(vienen en [cloud-github-actions-templates](https://github.com/haulmer/cloud-github-actions-templates)).
En CI se leen desde la rama base del PR, así que un PR no puede relajar sus propias reglas.

> OCR revisa con un LLM: no tiene reglas deterministas propias. La parte determinista (Sonar, Grype, Gitleaks,
> linters, build) la siguen aportando los quality gates de la organización, que corren junto al review IA.

---

## 1. Configurar tu workstation (una vez)

```bash
curl -fsSL https://raw.githubusercontent.com/haulmer/open-code-review/main/haulmer/dev/ocr-setup.sh | bash
```

El script instala la versión validada de `ocr` (hoy **1.14.4**), te pregunta con qué LLM vas a trabajar,
guarda la key en el llavero del sistema (macOS Keychain o libsecret) y corre `ocr llm test`.
La key **no** queda en claro en `~/.opencodereview/config.json`: OCR la lee en cada ejecución con `api_key_cmd`.

| Perfil | Para quién | Notas |
|---|---|---|
| `anthropic` | La mayoría: API key propia de [console.anthropic.com](https://console.anthropic.com) | Modelo por defecto `claude-sonnet-5`. Usa `--model` para otro. |
| `openai` | API key propia de OpenAI | El modelo debe soportar tool calling. |
| `custom` | Endpoint propio OpenAI- o Anthropic-compatible (LiteLLM, vLLM, Azure OpenAI…) | Pide URL, protocolo, modelo y header. |
| `gateway` | Gateway de inferencia de Haulmer (`https://inference.haulmer.net`) | Protocolo Anthropic con `x-api-key`; timeout de 10 min por request. |

Sin preguntas: `ocr-setup.sh --profile anthropic --model claude-sonnet-5`.
Para cambiar de perfil, vuelve a correr el script; cada perfil queda guardado y `provider` apunta al último.
Para usar otro puntualmente: `ocr review --provider openai`.

### Sólo tengo suscripción de Claude Code (Pro/Max/Team)

La suscripción no sirve como API key de OCR. Usa el **modo delegate**: el review lo hace el modelo
de tu Claude Code siguiendo el pipeline de OCR, sin key extra.

```
/open-code-review:delegate-review
```

---

## 2. Uso diario

Desde la raíz del repo:

| Comando | Qué revisa |
|---|---|
| `ocr review` | Cambios sin commitear (incluye archivos nuevos) |
| `ocr review --from origin/develop` | Todo lo que va a ir en tu PR |
| `ocr review --commit <sha>` | Un commit |
| `ocr review --preview` | Qué archivos revisaría y por qué excluye otros (no llama al LLM) |
| `ocr rules check <archivo>` | Qué regla aplica a un archivo |
| `ocr viewer` | UI local con las sesiones anteriores (`localhost:5483`) |

En repos creados desde el template de Haulmer:

```bash
make review          # rama actual contra $(BASE) (develop por defecto)
make review-json     # igual, resultado en review.json
make preview         # sin LLM
make hooks           # activa el hook pre-push
```

### Hook pre-push

`make hooks` (o `git config core.hooksPath .githooks`) activa `.githooks/pre-push`:
revisa los commits que vas a subir, imprime los hallazgos y **bloquea el push si hay `critical` o `high`**.
Si el LLM no responde (red, key, cuota) avisa y deja pasar. Para saltarlo una vez: `SKIP_OCR=1 git push`.

### Claude Code

Los repos del template ya declaran el plugin en `.claude/settings.json`. Si no, instálalo a mano:

```
/plugin marketplace add haulmer/open-code-review
/plugin install open-code-review@open-code-review
```

- `/open-code-review:review`: corre `ocr review` con tu config y Claude prioriza y **aplica los arreglos** (pídele que sólo liste si no quieres cambios).
- `/open-code-review:delegate-review`: el review lo hace el modelo de Claude Code (sin key de OCR).

### Controlar el gasto (es tu key)

- `--effort low` hace una sola ronda (por defecto `medium` = 2).
- `--max-tokens-budget 500000` corta el run al llegar al tope.
- Revisa diffs acotados (`--from` contra la rama base) en vez de `ocr scan` sobre todo el repo.
- El resumen de tokens consumidos sale al final de cada review y en `ocr session show <id>`.

---

## 3. CI/CD

El job vive en `haulmer/cloud-quality-gates` (`ai-code-review.yml`) y se activa con `ai_review: true` en el
`quality-gates.yml` del repo. Ver el README de cloud-quality-gates para inputs, secretos y variables.
Resumen para habilitar un repo:

1. Secreto del repo `OCR_LLM_API_KEY` (mismo nombre en todos los repos; cada repo pone su propia key).
2. Opcional, variables del repo si no usa Anthropic: `OCR_LLM_URL`, `OCR_LLM_MODEL`, `OCR_LLM_PROTOCOL`, `OCR_LLM_AUTH_HEADER`.
3. En `.github/workflows/quality-gates.yml`: `ai_review: true` y `permissions: pull-requests: write` en el job.
4. Opcional, para pedir una revisión de seguridad con un comentario `@review` en el PR: copiar
   `.github/workflows/ai-review-command.yml` de `haulmer/cloud-github-actions-templates` a la rama por defecto del repo.
   Es informativa y no cambia el check del PR.

---

## 4. Mantención del fork (equipo Cloud)

### Versiones

- CI usa la Action fijada a un tag propio `haulmer-vX.Y.Z` (p. ej. `haulmer/open-code-review@haulmer-v1.14.4`)
  y el CLI pinneado con `ocr_version`. Mover `main` del fork no cambia lo que corre en CI.
- Los tags `haulmer-v*` no disparan `release.yml` (que escucha `v*`).
- Para adoptar una versión nueva de upstream:
  1. Mergear el PR de sync (ver abajo) o sincronizar a mano.
  2. Probar en `haulmer/demo-open-code-review` apuntando a la rama.
  3. `git tag haulmer-vX.Y.Z <sha> && git push origin haulmer-vX.Y.Z`.
  4. Actualizar `OCR_VERSION` en `haulmer/dev/ocr-setup.sh` y la referencia en `cloud-quality-gates/.github/workflows/ai-code-review.yml`.

### Sync con upstream

`.github/workflows/haulmer-upstream-sync.yml` abre cada lunes un PR `chore: sync upstream <sha>`.
Requisitos (una vez):

1. Habilitar Actions en el fork (*Actions → I understand my workflows, go ahead and enable them*).
2. Deshabilitar los workflows de upstream que no aplican al fork, para no gastar minutos ni publicar nada:
   ```bash
   for w in deploy-pages.yml release.yml ocr-review.yml codeql.yml pr-commit-policy.yml translation-sync.yml; do
     gh workflow disable "$w" -R haulmer/open-code-review
   done
   ```
3. Crear el secreto `UPSTREAM_SYNC_TOKEN` (fine-grained PAT o token de GitHub App con *contents*, *pull-requests*
   y *workflows* en escritura sobre este repo). `GITHUB_TOKEN` no puede empujar cambios de upstream en `.github/workflows`.

Sin el workflow, el sync manual es `gh repo sync haulmer/open-code-review --source alibaba/open-code-review`.
