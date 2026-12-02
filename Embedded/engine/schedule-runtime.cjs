// The schedule service assigns its runtime at the end of startup, just before driving overdue work.
// Install on both the current runtime and its replacements, preserving other plugins' accessors.
function onRuntime(service, install) {
  if (!service) return;
  const prior = Object.getOwnPropertyDescriptor(service, 'runtime');
  let current = service.runtime;
  Object.defineProperty(service, 'runtime', {
    configurable: true, enumerable: true,
    get: () => prior?.get ? prior.get.call(service) : current,
    set(value) {
      if (prior?.set) prior.set.call(service, value); else current = value;
      install(value);
    },
  });
  install(service.runtime);
}


exports.onRuntime = onRuntime;
