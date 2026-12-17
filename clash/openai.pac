function FindProxyForURL(url, host) {
  if (/(^|\.)(chatgpt\.com|openai\.com|oaistatic\.com|oaiusercontent\.com|oaistatsig\.com|chatgpt\.livekit\.cloud)\.?$/i.test(host)) {
    return "PROXY 127.0.0.1:7897; DIRECT";
  }
  return "DIRECT";
}
