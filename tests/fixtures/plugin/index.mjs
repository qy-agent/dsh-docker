export default function apply(_context, config) {
  console.info('DSH_DOCKER_SMOKE_PLUGIN_LOADED');
  console.info('DSH_DOCKER_SMOKE_PLUGIN_CONFIG', config?.marker ?? 'unset');
}
