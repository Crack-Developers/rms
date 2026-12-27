import type os from 'node:os';
import { describe, expect, it } from 'vitest';
import { selectPreferredLanIpv4 } from '../../src/config/env.js';

function ipv4(address: string, internal = false): os.NetworkInterfaceInfo {
  return {
    address,
    netmask: '255.255.255.0',
    family: 'IPv4',
    mac: '00:00:00:00:00:00',
    internal,
    cidr: `${address}/24`,
  };
}

describe('selectPreferredLanIpv4', () => {
  it('prefers Wi-Fi over virtual adapters like vEthernet (WSL), Docker, and VMware', () => {
    const result = selectPreferredLanIpv4({
      'vEthernet (WSL)': [ipv4('172.24.16.1')],
      'VMware Network Adapter VMnet1': [ipv4('192.168.56.1')],
      'Wi-Fi': [ipv4('192.168.1.42')],
    });
    expect(result).toBe('192.168.1.42');
  });

  it('prefers Wi-Fi over Ethernet and ignores loopback and APIPA 169.254.x.x', () => {
    const result = selectPreferredLanIpv4({
      'Loopback Pseudo-Interface 1': [ipv4('127.0.0.1', true)],
      Ethernet: [ipv4('169.254.10.20')],
      'Ethernet 2': [ipv4('10.0.0.12')],
      'Wi-Fi': [ipv4('10.28.137.195')],
    });
    expect(result).toBe('10.28.137.195');
  });

  it('falls back to Ethernet when Wi-Fi is not connected', () => {
    const result = selectPreferredLanIpv4({
      'vEthernet (Default Switch)': [ipv4('172.22.0.1')],
      Ethernet: [ipv4('192.168.0.15')],
    });
    expect(result).toBe('192.168.0.15');
  });

  it('returns null when only loopback or APIPA addresses exist', () => {
    const result = selectPreferredLanIpv4({
      lo: [ipv4('127.0.0.1', true)],
      eth0: [ipv4('169.254.5.6')],
    });
    expect(result).toBeNull();
  });
});
