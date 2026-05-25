[CmdletBinding()]
param(
    [string]$OutputPath = (Join-Path (Split-Path -Parent $PSScriptRoot) "tools\socks-connect.exe")
)

$ErrorActionPreference = "Stop"

$outputDir = Split-Path -Parent $OutputPath
New-Item -ItemType Directory -Force -Path $outputDir | Out-Null

$source = @'
using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading.Tasks;

public class SocksConnect
{
    public static int Main(string[] args)
    {
        if (args.Length != 4)
        {
            Console.Error.WriteLine("usage: socks-connect <proxyHost> <proxyPort> <destHost> <destPort>");
            return 2;
        }

        string proxyHost = args[0];
        int proxyPort = int.Parse(args[1]);
        string destHost = args[2];
        int destPort = int.Parse(args[3]);

        try
        {
            using (var client = new TcpClient())
            {
                client.NoDelay = true;
                client.Connect(proxyHost, proxyPort);
                using (NetworkStream network = client.GetStream())
                {
                    Socks5Connect(network, destHost, destPort);

                    Stream stdin = Console.OpenStandardInput();
                    Stream stdout = Console.OpenStandardOutput();

                    Task upstream = Task.Run(() =>
                    {
                        try
                        {
                            stdin.CopyTo(network);
                            client.Client.Shutdown(SocketShutdown.Send);
                        }
                        catch
                        {
                        }
                    });

                    Task downstream = Task.Run(() =>
                    {
                        try
                        {
                            network.CopyTo(stdout);
                        }
                        catch
                        {
                        }
                    });

                    downstream.Wait();
                }
            }

            return 0;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine("socks-connect: " + ex.Message);
            return 1;
        }
    }

    private static void Socks5Connect(NetworkStream stream, string host, int port)
    {
        stream.Write(new byte[] { 0x05, 0x01, 0x00 }, 0, 3);

        byte[] auth = ReadExact(stream, 2);
        if (auth[0] != 0x05 || auth[1] != 0x00)
        {
            throw new Exception("SOCKS5 proxy did not accept no-auth method");
        }

        byte[] hostBytes;
        byte atyp;

        IPAddress ip;
        if (IPAddress.TryParse(host, out ip))
        {
            hostBytes = ip.GetAddressBytes();
            atyp = ip.AddressFamily == AddressFamily.InterNetwork ? (byte)0x01 : (byte)0x04;
        }
        else
        {
            hostBytes = Encoding.ASCII.GetBytes(host);
            if (hostBytes.Length > 255)
            {
                throw new Exception("destination host is too long for SOCKS5 domain form");
            }
            atyp = 0x03;
        }

        using (var request = new MemoryStream())
        {
            request.WriteByte(0x05);
            request.WriteByte(0x01);
            request.WriteByte(0x00);
            request.WriteByte(atyp);

            if (atyp == 0x03)
            {
                request.WriteByte((byte)hostBytes.Length);
            }

            request.Write(hostBytes, 0, hostBytes.Length);
            request.WriteByte((byte)((port >> 8) & 0xff));
            request.WriteByte((byte)(port & 0xff));

            byte[] bytes = request.ToArray();
            stream.Write(bytes, 0, bytes.Length);
        }

        byte[] header = ReadExact(stream, 4);
        if (header[0] != 0x05 || header[1] != 0x00)
        {
            throw new Exception("SOCKS5 connect failed with reply code " + header[1]);
        }

        int addressBytes;
        if (header[3] == 0x01)
        {
            addressBytes = 4;
        }
        else if (header[3] == 0x04)
        {
            addressBytes = 16;
        }
        else if (header[3] == 0x03)
        {
            addressBytes = stream.ReadByte();
            if (addressBytes < 0) throw new EndOfStreamException();
        }
        else
        {
            throw new Exception("SOCKS5 proxy returned unknown address type");
        }

        ReadExact(stream, addressBytes + 2);
    }

    private static byte[] ReadExact(Stream stream, int count)
    {
        byte[] buffer = new byte[count];
        int offset = 0;
        while (offset < count)
        {
            int read = stream.Read(buffer, offset, count - offset);
            if (read <= 0)
            {
                throw new EndOfStreamException();
            }
            offset += read;
        }
        return buffer;
    }
}
'@

Add-Type -TypeDefinition $source -OutputAssembly $OutputPath -OutputType ConsoleApplication
Write-Host "Built SOCKS ProxyCommand helper: $OutputPath"
