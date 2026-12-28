# Private routing gateway configuration

Copy the public starter file before first deployment:

```bash
mkdir -p config
cp ../regions.example.json config/regions.json
```

Edit `config/regions.json` with actual backend URLs and metadata. This directory is mounted read-only inside the gateway. The gateway watches this directory and accepts an atomic replacement only when the new JSON passes validation. To deploy a change without a gateway restart, write a temporary file in this directory and rename it over `regions.json`:

```bash
node ../validate-registry.mjs config/regions.next.json --strict
mv config/regions.next.json config/regions.json
```

Do not commit real production backend configuration or secrets.
