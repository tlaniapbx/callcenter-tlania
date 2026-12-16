# Informe base de PHPCompatibility (PHP 8.4)

Resultado de la revisión estática con PHPCompatibility sobre `modules/` y `setup/`.
El trabajo «PHPCompatibility 8.4 (Advisory)» de `.github/workflows/ci-debian13.yml`
ejecuta la misma revisión en cada push y PR; solo avisa y no bloquea.

- Fecha: 2026-12-16, commit base `5f26756`.
- Herramientas: PHP_CodeSniffer 4.0.4 y PHPCompatibility `dev-develop` (10.x, `5869080`).
- Comando:

```bash
phpcs --standard=PHPCompatibility --runtime-set testVersion 8.4 \
  --extensions=php modules/ setup/
```

## Resultado

2 errores y 1 aviso en 3 archivos. Ninguno impide que el módulo funcione en PHP 8.4:
la sintaxis está limpia (`tests/lint.sh` en PHP 8.4.28 y 8.5.4) y las pruebas
T1–T17 pasaron en las VMs del laboratorio.

| Archivo | Línea | Tipo | Hallazgo | Evaluación |
|---|---|---|---|---|
| `modules/agent_console/libs/issabel2.lib.php` | 370 | Error | `ob_implicit_flush(1)`: el parámetro `$enable` espera un booleano. | PHP convierte `1` en `true` sin aviso (sin `strict_types`). Se puede cambiar a `true` cuando se toque ese archivo. |
| `setup/dialer_process/dialer/phpagi.php` | 1758 | Error | `debug_backtrace()` muestra el valor actual de los argumentos desde PHP 7.0. | Solo informativo: se usa en un mensaje de depuración. |
| `setup/dialer_process/dialer/ConfigDB.class.php` | 443 | Aviso | Igual que el anterior. | Solo informativo: se usa para registrar quién llamó a una propiedad inválida. |

Un hallazgo nuevo que no esté en esta tabla debe revisarse antes de fusionar.
