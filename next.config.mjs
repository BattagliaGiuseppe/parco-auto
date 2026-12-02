import { buildAimBridgePackage } from "./scripts/build-aim-bridge-package.mjs";

/** @type {import('next').NextConfig} */
const nextConfig = { reactStrictMode: true };

export default function config(phase) {
  // Generate before Next resolves the server-side release routes.
  if (phase === "phase-production-build" || phase === "phase-development-server") {
    buildAimBridgePackage();
  }
  return nextConfig;
}
