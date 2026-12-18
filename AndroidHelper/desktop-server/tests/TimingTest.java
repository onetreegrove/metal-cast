package com.genymobile.scrcpy.control;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.util.ArrayList;
import java.util.Arrays;
import javax.crypto.Cipher;
import javax.crypto.spec.SecretKeySpec;
import javax.crypto.AEADBadTagException;
import java.nio.ByteBuffer;
import java.util.concurrent.atomic.AtomicInteger;

public final class TimingTest {
    private static void touch(DataOutputStream out, int action, int x, int width) throws Exception {
        out.writeByte(2);
        out.writeByte(action);
        out.writeLong(-2);
        out.writeInt(x);
        out.writeInt(10);
        out.writeShort(width);
        out.writeShort(720);
        out.writeShort(65535);
        out.writeInt(0);
        out.writeInt(1);
    }

    public static void main(String[] args) throws Exception {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        DataOutputStream out = new DataOutputStream(bytes);
        out.writeByte(11); // rotate must not consume a network probe
        out.writeByte(15);
        out.writeByte(0x84);
        out.writeInt(3);
        out.writeByte(75);
        out.writeByte(0x85);
        out.writeInt(42);
        touch(out, 0, 1, 360);
        for (int x = 2; x <= 20; x++) touch(out, 2, x, 360);
        touch(out, 2, 21, 384);
        touch(out, 1, 22, 384);
        ControlMessageReader reader = new ControlMessageReader(new ByteArrayInputStream(bytes.toByteArray()));
        assert reader.read().getType() == 11;
        assert reader.read().getType() == 15;
        assert reader.read().getDesktopPercent() == 75;
        assert reader.read().traceId == 42;
        assert reader.read().getPosition().getPoint().getX() == 20;
        assert reader.read().getPosition().getPoint().getX() == 21;
        assert reader.read().getAction() == 1;

        bytes.reset();
        DeviceMessageWriter writer = new DeviceMessageWriter(bytes);
        AtomicInteger updates = new AtomicInteger();
        DeviceMessage budget = DeviceMessage.createDesktopNetwork(123, updates::incrementAndGet);
        assert updates.get() == 0;
        writer.write(budget);
        assert updates.get() == 1;
        writer.write(DeviceMessage.desktopInput(42, 1000, 2000));
        ByteBuffer reply = ByteBuffer.wrap(bytes.toByteArray());
        assert reply.get() == (byte) 0x84 && reply.getInt() == 123 && reply.getInt() == 1;
        assert reply.get() == (byte) 0x85 && reply.getInt() == 42;
        assert reply.getLong() == 1000 && reply.getLong() == 2000 && !reply.hasRemaining();

        // The direct socket can close after Android injected a touch but
        // before its ACK reached the Mac. Replaying it must have no effect.
        ArrayList<Integer> positions = new ArrayList<>();
        DirectInput receiver = new DirectInput(m -> positions.add(m.getPosition().getPoint().getX()));
        bytes.reset();
        touch(out, 0, 11, 360);
        byte[] down = bytes.toByteArray();
        receiver.deliver(1, down);
        receiver.deliver(1, down);
        bytes.reset();
        touch(out, 2, 21, 360);
        out.writeByte(0x85);
        out.writeInt(12);
        touch(out, 1, 22, 360);
        receiver.deliver(2, bytes.toByteArray());
        receiver.deliver(2, bytes.toByteArray());
        assert positions.equals(Arrays.asList(11, 21, 22));
        for (byte[] invalid : new byte[][]{new byte[0], new byte[]{11}, new byte[]{(byte) 0x85, 0, 0, 0, 2, 4},
                Arrays.copyOf(down, 30), Arrays.copyOf(down, 33)}) {
            try {
                receiver.deliver(3, invalid);
                throw new AssertionError("Malformed input");
            } catch (IOException expected) { }
        }
        try {
            receiver.deliver(4, down);
            throw new AssertionError("Sequence gap");
        } catch (IOException expected) { }
        assert positions.size() == 3;
        receiver.stop();
        receiver.deliver(3, down);
        assert positions.size() == 3;

        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        SecretKeySpec key = new SecretKeySpec(new byte[32], "AES");
        byte[] sealed = DirectInput.crypt(cipher, Cipher.ENCRYPT_MODE, key, false, 1, down);
        assert Arrays.equals(DirectInput.crypt(cipher, Cipher.DECRYPT_MODE, key, false, 1, sealed), down);
        sealed[0] ^= 1;
        try {
            DirectInput.crypt(cipher, Cipher.DECRYPT_MODE, key, false, 1, sealed);
            throw new AssertionError("Tampered input");
        } catch (AEADBadTagException expected) { }
    }
}
