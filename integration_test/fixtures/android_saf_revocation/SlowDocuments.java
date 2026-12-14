package dev.zeroplayer.saf_fixture;

import android.database.Cursor;
import android.database.MatrixCursor;
import android.os.CancellationSignal;
import android.os.ParcelFileDescriptor;
import android.provider.DocumentsContract.Document;
import android.provider.DocumentsContract.Root;
import android.provider.DocumentsProvider;
import android.util.Log;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

public final class SlowDocuments extends DocumentsProvider {
    private static final String TAG = "ZeroPlayerSafFixture";
    private static final String ROOT = "root";
    private static final String SOURCE = "slow-read";
    private static final String OPEN = "HeldOpen.txt";
    private static final String WRITE = "HeldWrite.txt";
    private static final int SOURCE_BYTES = 64 * 1024;
    private static final int FIRST = 4096;
    private final Set<String> outputs = ConcurrentHashMap.newKeySet();

    @Override public boolean onCreate() { return true; }

    @Override public Cursor queryRoots(String[] columns) {
        MatrixCursor cursor = new MatrixCursor(columns == null ? new String[] {
            Root.COLUMN_ROOT_ID, Root.COLUMN_TITLE, Root.COLUMN_DOCUMENT_ID,
            Root.COLUMN_FLAGS, Root.COLUMN_MIME_TYPES
        } : columns);
        MatrixCursor.RowBuilder row = cursor.newRow();
        row.add(Root.COLUMN_ROOT_ID, ROOT);
        row.add(Root.COLUMN_TITLE, "Zero Player SAF");
        row.add(Root.COLUMN_DOCUMENT_ID, ROOT);
        row.add(Root.COLUMN_FLAGS, Root.FLAG_SUPPORTS_CREATE);
        row.add(Root.COLUMN_MIME_TYPES, "text/plain");
        return cursor;
    }

    @Override public Cursor queryDocument(String id, String[] columns) throws FileNotFoundException {
        MatrixCursor cursor = documents(columns);
        add(cursor, id);
        return cursor;
    }

    @Override public Cursor queryChildDocuments(String id, String[] columns, String sortOrder)
        throws FileNotFoundException {
        if (!ROOT.equals(id)) throw new FileNotFoundException(id);
        MatrixCursor cursor = documents(columns);
        add(cursor, SOURCE);
        for (String output : outputs) add(cursor, output);
        return cursor;
    }

    private MatrixCursor documents(String[] columns) {
        return new MatrixCursor(columns == null ? new String[] {
            Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME,
            Document.COLUMN_MIME_TYPE, Document.COLUMN_FLAGS, Document.COLUMN_SIZE
        } : columns);
    }

    private void add(MatrixCursor cursor, String id) throws FileNotFoundException {
        boolean directory = ROOT.equals(id);
        boolean source = SOURCE.equals(id);
        if (!directory && !source && !outputs.contains(id)) throw new FileNotFoundException(id);
        MatrixCursor.RowBuilder row = cursor.newRow();
        row.add(Document.COLUMN_DOCUMENT_ID, id);
        row.add(Document.COLUMN_DISPLAY_NAME, directory ? "Zero Player SAF" : source ? "SlowRead.TXT" : id);
        row.add(Document.COLUMN_MIME_TYPE, directory ? Document.MIME_TYPE_DIR : "text/plain");
        row.add(Document.COLUMN_FLAGS, directory ? Document.FLAG_DIR_SUPPORTS_CREATE :
            source ? 0 : Document.FLAG_SUPPORTS_WRITE | Document.FLAG_SUPPORTS_DELETE);
        row.add(Document.COLUMN_SIZE, source ? SOURCE_BYTES : null);
    }

    @Override public String createDocument(String parent, String mime, String name) throws FileNotFoundException {
        if (!ROOT.equals(parent) || !"text/plain".equals(mime) || (!OPEN.equals(name) && !WRITE.equals(name)) ||
            !outputs.add(name)) throw new FileNotFoundException(name);
        Log.i(TAG, "create " + name);
        return name;
    }

    @Override public void deleteDocument(String id) throws FileNotFoundException {
        if (!outputs.remove(id)) throw new FileNotFoundException(id);
        Log.i(TAG, "delete " + id);
    }

    @Override public ParcelFileDescriptor openDocument(String id, String mode, CancellationSignal signal)
        throws FileNotFoundException {
        try {
            if (SOURCE.equals(id) && "r".equals(mode)) return slowSource();
            if (outputs.contains(id) && mode.startsWith("w")) {
                if (OPEN.equals(id)) waitForOpenCancellation(signal);
                if (WRITE.equals(id)) return slowDestination();
            }
            throw new FileNotFoundException(id);
        } catch (IOException error) {
            throw new FileNotFoundException(error.getMessage());
        }
    }

    private void waitForOpenCancellation(CancellationSignal signal) throws IOException {
        Log.i(TAG, "open-wait signal=" + (signal != null));
        final long end = System.nanoTime() + 45_000_000_000L;
        while (System.nanoTime() < end && !gate("open.released")) {
            if (signal != null && signal.isCanceled()) {
                Log.i(TAG, "open-cancelled");
                signal.throwIfCanceled();
            }
            try {
                Thread.sleep(30);
            } catch (InterruptedException error) {
                Thread.currentThread().interrupt();
                throw new IOException(error);
            }
        }
        Log.i(TAG, "open-released-without-cancellation");
        throw new IOException("Fixture writer was not cancelled");
    }

    private ParcelFileDescriptor slowSource() throws IOException {
        ParcelFileDescriptor[] pipe = ParcelFileDescriptor.createReliablePipe();
        new Thread(() -> {
            byte[] first = new byte[FIRST];
            Arrays.fill(first, (byte)' ');
            byte[] header = "第一章\n合成导入正文。\n".getBytes(StandardCharsets.UTF_8);
            System.arraycopy(header, 0, first, 0, header.length);
            try (ParcelFileDescriptor.AutoCloseOutputStream out =
                     new ParcelFileDescriptor.AutoCloseOutputStream(pipe[1])) {
                out.write(first);
                Log.i(TAG, "read-wait bytes=" + FIRST);
                waitForGate("read.drain");
                byte[] remainder = new byte[SOURCE_BYTES - FIRST];
                Arrays.fill(remainder, (byte)' ');
                out.write(remainder);
                Log.i(TAG, "read-finished");
            } catch (IOException error) {
                Log.i(TAG, "read-peer-closed");
            }
        }, "saf-fixture-read").start();
        return pipe[0];
    }

    private ParcelFileDescriptor slowDestination() throws IOException {
        ParcelFileDescriptor[] pipe = ParcelFileDescriptor.createReliablePipe();
        new Thread(() -> {
            int total = 0;
            try (ParcelFileDescriptor.AutoCloseInputStream in =
                     new ParcelFileDescriptor.AutoCloseInputStream(pipe[0])) {
                byte[] buffer = new byte[FIRST];
                int first = in.read(buffer);
                if (first < 1) throw new IOException("Missing first output block");
                Log.i(TAG, "write-wait bytes=" + first);
                waitForGate("write.drain");
                total = first;
                int count;
                while ((count = in.read(buffer)) != -1) total += count;
                Log.i(TAG, "write-closed bytes=" + total);
            } catch (IOException error) {
                Log.i(TAG, "write-error bytes=" + total + " " + error.getMessage());
            }
        }, "saf-fixture-write").start();
        return pipe[1];
    }

    private boolean gate(String name) {
        return new File(getContext().getCacheDir(), name).isFile();
    }

    private void waitForGate(String name) throws IOException {
        final long end = System.nanoTime() + 45_000_000_000L;
        while (System.nanoTime() < end) {
            if (gate(name)) return;
            try {
                Thread.sleep(30);
            } catch (InterruptedException error) {
                Thread.currentThread().interrupt();
                throw new IOException(error);
            }
        }
        throw new IOException("Fixture gate timed out: " + name);
    }
}
