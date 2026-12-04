using System;
using System.Collections;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Threading;

namespace Prj14
{
    public sealed class UdpResult
    {
        public string Version { get { return "prj14-udp-1.0"; } }
        public string Mode { get; set; }
        public string RunId { get; set; }
        public string LocalIp { get; set; }
        public string PeerIp { get; set; }
        public int PayloadBytes { get; set; }
        public int Requested { get; set; }
        public int Sent { get; set; }
        public int CorrectUnique { get; set; }
        public int Missing { get; set; }
        public int Corrupt { get; set; }
        public int Duplicates { get; set; }
        public int Reordered { get; set; }
        public int ForeignRun { get; set; }
        public int OutOfRange { get; set; }
        public int PacingResyncs { get; set; }
        public int SocketBufferBytes { get; set; }
        public string FirstPacketUtc { get; set; }
        public string LastPacketUtc { get; set; }
        public double DurationSeconds { get; set; }
        public double PayloadMbps { get; set; }
        public double ApplicationMbps { get; set; }
        public double PacketsPerSecond { get; set; }
        public int FirstMissing { get; set; }
    }

    public static class Udp
    {
        private const int Header = 24;
        private const int SenderPort = 47002;
        private const int ReceiverPort = 47001;

        [DllImport("msvcrt.dll", CallingConvention = CallingConvention.Cdecl)]
        private static extern int memcmp(IntPtr first, IntPtr second, UIntPtr count);

        private static byte[][] Patterns(Guid run, int size)
        {
            byte[] id = run.ToByteArray();
            byte[][] buffers = new byte[256][];
            // Each packet sequence selects an independently generated body.
            // Reuse the buffers so the packet loop does not allocate.
            for (int n = 0; n < buffers.Length; ++n)
            {
                byte[] packet = new byte[size];
                Buffer.BlockCopy(id, 0, packet, 0, 16);
                uint state = 0x51A77E43u ^ (uint)n;
                for (int i = Header; i < packet.Length; ++i)
                {
                    state ^= state << 13;
                    state ^= state >> 17;
                    state ^= state << 5;
                    packet[i] = (byte)state;
                }
                buffers[n] = packet;
            }
            return buffers;
        }

        private static void WriteSequence(byte[] packet, int sequence)
        {
            // Little-endian uint64, with configured sequence counts below 2^31.
            packet[16] = (byte)sequence;
            packet[17] = (byte)(sequence >> 8);
            packet[18] = (byte)(sequence >> 16);
            packet[19] = (byte)(sequence >> 24);
        }

        private static bool Equal(byte[] incoming, byte[] expected, int start, int count)
        {
            // Pinning is brief and comparable across PowerShell 5.1 and 7.
            GCHandle a = GCHandle.Alloc(incoming, GCHandleType.Pinned);
            GCHandle b = GCHandle.Alloc(expected, GCHandleType.Pinned);
            try
            {
                return memcmp(IntPtr.Add(a.AddrOfPinnedObject(), start),
                              IntPtr.Add(b.AddrOfPinnedObject(), start), (UIntPtr)(uint)count) == 0;
            }
            finally
            {
                a.Free();
                b.Free();
            }
        }

        private static UdpResult Result(string mode, IPAddress local, IPAddress peer, Guid id, int count, int size)
        {
            return new UdpResult { Mode = mode, LocalIp = local.ToString(), PeerIp = peer.ToString(),
                RunId = id.ToString(), Requested = count, PayloadBytes = size, FirstMissing = -1 };
        }

        private static void SetRates(UdpResult result, int packets, double interval, long first, long last)
        {
            if (first == 0) return;
            result.DurationSeconds = (last-first) / (double)Stopwatch.Frequency + interval;
            if (result.DurationSeconds <= 0) return;
            result.PacketsPerSecond = packets / result.DurationSeconds;
            result.PayloadMbps = result.PacketsPerSecond * result.PayloadBytes * 8 / 1000000;
            result.ApplicationMbps = result.PacketsPerSecond * (result.PayloadBytes - Header) * 8 / 1000000;
        }

        public static UdpResult Send(IPAddress local, IPAddress peer, Guid id, int count,
                                     int size, double pps, DateTime utcStart)
        {
            UdpResult result = Result("send", local, peer, id, count, size);
            byte[][] packets = Patterns(id, size);
            using (Socket socket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp))
            {
                socket.SendBufferSize = 4 * 1024 * 1024;
                socket.Bind(new IPEndPoint(local, SenderPort));
                socket.Connect(new IPEndPoint(peer, ReceiverPort));
                result.SocketBufferBytes = socket.SendBufferSize;
                while (DateTime.UtcNow < utcStart)
                {
                    if ((utcStart - DateTime.UtcNow).TotalMilliseconds > 3) Thread.Sleep(1);
                    else Thread.SpinWait(16);
                }
                double ticksPerPacket = Stopwatch.Frequency / pps;
                double due = Stopwatch.GetTimestamp();
                long first = 0, last = 0;
                for (int sequence = 0; sequence < count; ++sequence)
                {
                    while (Stopwatch.GetTimestamp() < due) Thread.SpinWait(4);
                    byte[] packet = packets[sequence & 255];
                    WriteSequence(packet, sequence);
                    int bytes = socket.Send(packet);
                    if (bytes != size) throw new IOException("Incomplete UDP send");
                    last = Stopwatch.GetTimestamp();
                    if (sequence == 0)
                    {
                        first = last;
                        result.FirstPacketUtc = DateTime.UtcNow.ToString("o");
                    }
                    ++result.Sent;
                    due += ticksPerPacket;
                    if (last - due > 8 * ticksPerPacket)
                    {
                        due = last + ticksPerPacket;
                        ++result.PacingResyncs;
                    }
                }
                result.LastPacketUtc = DateTime.UtcNow.ToString("o");
                SetRates(result, result.Sent, 1 / pps, first, last);
            }
            return result;
        }

        public static UdpResult Receive(IPAddress local, IPAddress peer, Guid id, int count,
                                        int size, double pps, TimeSpan timeout, string anomalyPath)
        {
            UdpResult result = Result("receive", local, peer, id, count, size);
            byte[][] packets = Patterns(id, size);
            BitArray seen = new BitArray(count);
            byte[] incoming = new byte[65536];
            byte[] firstAnomaly = null;
            int highest = -1;
            long first = 0, last = 0;
            long stop = Stopwatch.GetTimestamp() + (long)(timeout.TotalSeconds * Stopwatch.Frequency);
            using (Socket socket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp))
            {
                socket.ReceiveBufferSize = 16 * 1024 * 1024;
                socket.ReceiveTimeout = 100;
                socket.Bind(new IPEndPoint(local, ReceiverPort));
                socket.Connect(new IPEndPoint(peer, SenderPort));
                result.SocketBufferBytes = socket.ReceiveBufferSize;
                Console.WriteLine("RX_READY {0}:{1} UUID={2} UTC={3:o}", local, ReceiverPort, id, DateTime.UtcNow);
                while (Stopwatch.GetTimestamp() < stop)
                {
                    int length;
                    try { length = socket.Receive(incoming); }
                    catch (SocketException e)
                    {
                        if (e.SocketErrorCode == SocketError.TimedOut) continue;
                        throw;
                    }
                    long now = Stopwatch.GetTimestamp();
                    if (length < 16 || !Equal(incoming, packets[0], 0, 16))
                    {
                        ++result.ForeignRun;
                        continue;
                    }
                    if (length != size)
                    {
                        ++result.Corrupt;
                    }
                    else
                    {
                        long sequence = BitConverter.ToInt64(incoming, 16);
                        if (sequence < 0 || sequence >= count) ++result.OutOfRange;
                        else if (!Equal(incoming, packets[sequence & 255], Header, size - Header)) ++result.Corrupt;
                        else if (seen[(int)sequence]) ++result.Duplicates;
                        else
                        {
                            if (first == 0)
                            {
                                first = now;
                                result.FirstPacketUtc = DateTime.UtcNow.ToString("o");
                            }
                            last = now;
                            seen[(int)sequence] = true;
                            if (sequence < highest) ++result.Reordered;
                            else highest = (int)sequence;
                            ++result.CorrectUnique;
                            if (result.CorrectUnique == count)
                                stop = Math.Min(stop, now + Stopwatch.Frequency / 2);
                            continue;
                        }
                    }
                    if (firstAnomaly == null && !String.IsNullOrEmpty(anomalyPath))
                    {
                        firstAnomaly = new byte[length];
                        Buffer.BlockCopy(incoming, 0, firstAnomaly, 0, length);
                    }
                }
                if (firstAnomaly != null) File.WriteAllBytes(anomalyPath, firstAnomaly);
            }
            result.Missing = count - result.CorrectUnique;
            if (result.Missing != 0)
            {
                for (int n = 0; n < count; ++n)
                {
                    if (seen[n]) continue;
                    result.FirstMissing = n;
                    break;
                }
            }
            if (first != 0)
            {
                result.LastPacketUtc = DateTime.UtcNow.AddSeconds((last-Stopwatch.GetTimestamp()) /
                                      (double)Stopwatch.Frequency).ToString("o");
            }
            SetRates(result, result.CorrectUnique, 1 / pps, first, last);
            return result;
        }
    }
}
