-- loads the traffic stops extension when the mod is active
extensions.load('trafficStops')
setExtensionUnloadMode('trafficStops', 'manual')

extensions.load('trafficStopsViolations')
setExtensionUnloadMode('trafficStopsViolations', 'manual')

extensions.load('trafficStopsDispatch')
setExtensionUnloadMode('trafficStopsDispatch', 'manual')

extensions.load('trafficStopsUnits')
setExtensionUnloadMode('trafficStopsUnits', 'manual')

extensions.load('trafficStopsStreets')
setExtensionUnloadMode('trafficStopsStreets', 'manual')

extensions.load('trafficStopsAlpr')
setExtensionUnloadMode('trafficStopsAlpr', 'manual')

extensions.load('trafficStopsWeapons')
setExtensionUnloadMode('trafficStopsWeapons', 'manual')
