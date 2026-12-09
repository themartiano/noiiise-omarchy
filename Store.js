.pragma library
// Where the panel and the overlay find the service when the shell does not
// hand it to them. A replacement bar gives its widgets a facade without
// serviceFor(); `.pragma library` makes this one instance per engine, so the
// service and every surface meet here regardless of load order.
var _service = null

function set(service) {
  _service = service
}

function get() {
  return _service
}

// Only the instance that registered may unregister, so a reloaded service
// coming up before the old one is destroyed is not wiped out by it.
function clear(service) {
  if (_service === service) _service = null
}
