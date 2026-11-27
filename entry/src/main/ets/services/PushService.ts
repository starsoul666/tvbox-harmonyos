import { HttpClient } from './HttpClient';

/**
 * Outbound LAN push client compatible with TVBox Android `RemoteServer` (`/action` + `/api/updateUrl`).
 */
export class PushService {
  private readonly httpClient: HttpClient = new HttpClient();

  private buildBaseUrl(host: string, port: number): string {
    const trimmed = host.trim();
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed.endsWith('/') ? trimmed.substring(0, trimmed.length - 1) : trimmed;
    }
    const targetPort = port > 0 ? port : 9978;
    return `http://${trimmed}:${targetPort}`;
  }

  async pushUrl(host: string, port: number, url: string): Promise<void> {
    const baseUrl = this.buildBaseUrl(host, port);
    try {
      await this.httpClient.postFormText(`${baseUrl}/action`, {
        do: 'push',
        url
      });
    } catch (_firstError) {
      await this.httpClient.getText(`${baseUrl}/api/updateUrl?url=${encodeURIComponent(url)}`);
    }
  }

  async pushMirror(host: string, port: number, vodId: string, sourceKey: string): Promise<void> {
    const baseUrl = this.buildBaseUrl(host, port);
    await this.httpClient.postFormText(`${baseUrl}/action`, {
      do: 'mirror',
      id: vodId,
      sourceKey
    });
  }
}

export const pushService: PushService = new PushService();
