function readValue(argumentsList, index, flag) {
  const value = argumentsList[index + 1];
  if (!value || value.startsWith("--")) throw new Error(`${flag} requires a value`);
  return value;
}

export function parseArguments(argumentsList) {
  const options = {
    host: "0.0.0.0",
    posePort: 43152,
    smoothTrackPort: 0,
    smoothTrackYawScale: 1,
    smoothTrackPitchScale: 1,
    smoothTrackInvertYaw: false,
    smoothTrackInvertPitch: false,
    dashboardPort: 43153,
    adapter: "simulator",
    adapterModule: null,
    externalHost: "127.0.0.1",
    externalPort: 43154,
    lunaHost: "192.168.42.1",
    lunaPort: 6666,
    lunaMaxCommand: 20,
    lunaUpdateHz: 25,
  };

  for (let index = 0; index < argumentsList.length; index += 1) {
    const flag = argumentsList[index];
    switch (flag) {
      case "--host":
        options.host = readValue(argumentsList, index++, flag);
        break;
      case "--pose-port":
        options.posePort = Number(readValue(argumentsList, index++, flag));
        break;
      case "--smoothtrack-port":
      case "--opentrack-port":
        options.smoothTrackPort = Number(readValue(argumentsList, index++, flag));
        break;
      case "--smoothtrack-yaw-scale":
      case "--opentrack-yaw-scale":
        options.smoothTrackYawScale = Number(readValue(argumentsList, index++, flag));
        break;
      case "--smoothtrack-pitch-scale":
      case "--opentrack-pitch-scale":
        options.smoothTrackPitchScale = Number(readValue(argumentsList, index++, flag));
        break;
      case "--smoothtrack-invert-yaw":
      case "--opentrack-invert-yaw":
        options.smoothTrackInvertYaw = true;
        break;
      case "--smoothtrack-invert-pitch":
      case "--opentrack-invert-pitch":
        options.smoothTrackInvertPitch = true;
        break;
      case "--dashboard-port":
        options.dashboardPort = Number(readValue(argumentsList, index++, flag));
        break;
      case "--adapter":
        options.adapter = readValue(argumentsList, index++, flag);
        break;
      case "--adapter-module":
        options.adapterModule = readValue(argumentsList, index++, flag);
        break;
      case "--external-host":
        options.externalHost = readValue(argumentsList, index++, flag);
        break;
      case "--external-port":
        options.externalPort = Number(readValue(argumentsList, index++, flag));
        break;
      case "--luna-host":
        options.lunaHost = readValue(argumentsList, index++, flag);
        break;
      case "--luna-port":
        options.lunaPort = Number(readValue(argumentsList, index++, flag));
        break;
      case "--luna-max-command":
        options.lunaMaxCommand = Number(readValue(argumentsList, index++, flag));
        break;
      case "--luna-update-hz":
        options.lunaUpdateHz = Number(readValue(argumentsList, index++, flag));
        break;
      default:
        throw new Error(`unknown argument: ${flag}`);
    }
  }

  for (const [name, port] of [
    ["posePort", options.posePort],
    ["dashboardPort", options.dashboardPort],
    ["externalPort", options.externalPort],
    ["lunaPort", options.lunaPort],
  ]) {
    if (!Number.isInteger(port) || port < 1 || port > 65535) {
      throw new Error(`${name} must be an integer from 1 to 65535`);
    }
  }
  if (!Number.isInteger(options.smoothTrackPort) || options.smoothTrackPort < 0 || options.smoothTrackPort > 65535) {
    throw new Error("smoothTrackPort must be 0 or an integer from 1 to 65535");
  }
  for (const [name, scale] of [
    ["smoothTrackYawScale", options.smoothTrackYawScale],
    ["smoothTrackPitchScale", options.smoothTrackPitchScale],
  ]) {
    if (!Number.isFinite(scale) || scale < 0.1 || scale > 5) {
      throw new Error(`${name} must be from 0.1 to 5`);
    }
  }
  if (!Number.isInteger(options.lunaMaxCommand) || options.lunaMaxCommand < 1 || options.lunaMaxCommand > 20) {
    throw new Error("lunaMaxCommand must be an integer from 1 to 20");
  }
  if (!Number.isFinite(options.lunaUpdateHz) || options.lunaUpdateHz < 5 || options.lunaUpdateHz > 30) {
    throw new Error("lunaUpdateHz must be from 5 to 30");
  }
  return options;
}
