# Render Benchmarking

Display presentation is always tear-free KMS page flips paced by each
output's frame clock; there is no unpaced display mode. Use `collider benchmark` for
deterministic, release-built headless throughput baselines. Use
`collider run --tracy` when the measurement must include the real KMS
submission and page-flip path.

From the monorepo root, run:

```sh
collider benchmark
```
