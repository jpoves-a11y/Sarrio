// La web empaquetada (scripts/bundle-web.mjs): wrangler la importa como datos (regla por defecto de *.bin)
declare module "*.bin" {
  const data: ArrayBuffer;
  export default data;
}
