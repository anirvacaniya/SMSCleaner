// swiftc -parse-as-library Sources/{ChatDatabase,Models,L10n,TypedStreamParser}.swift Tools/VerifyDatabase.swift -o /tmp/sms-check
import Foundation
import SQLite3

@main struct VerifyDatabase {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let db = ChatDatabase(path: root.appendingPathComponent("test.db").path)
        var conn: OpaquePointer?
        precondition(sqlite3_open(db.dbPath, &conn) == SQLITE_OK)
        defer { sqlite3_close(conn) }
        func sql(_ s: String) {
            precondition(sqlite3_exec(conn, s, nil, nil, nil) == SQLITE_OK, String(cString: sqlite3_errmsg(conn)))
        }
        sql("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE message(date INTEGER,is_from_me INTEGER,text TEXT,attributedBody BLOB,handle_id INTEGER,guid TEXT,cache_has_attachments INTEGER);
            CREATE TABLE chat(display_name TEXT,chat_identifier TEXT);
            CREATE TABLE handle(id TEXT);
            CREATE TABLE chat_message_join(chat_id INTEGER,message_id INTEGER,message_date INTEGER,UNIQUE(chat_id,message_id));
            CREATE TABLE chat_recoverable_message_join(chat_id INTEGER,message_id INTEGER,delete_date INTEGER,ck_sync_state INTEGER,UNIQUE(chat_id,message_id));
            INSERT INTO chat VALUES ('','106123');
            INSERT INTO handle VALUES ('+86106123');
            INSERT INTO message VALUES (500,0,'測試',NULL,1,'a',0),(400,0,NULL,NULL,1,'b',1);
            INSERT INTO chat_message_join VALUES(1,1,500),(1,2,400);
            """)
        let rows = try db.loadAllMessages()
        precondition(rows.count == 2 && rows[0].categoryFlags.contains(.gw106))
        precondition(ChatDatabase.filterMessages(rows, keyword: "测试", scope: 1, fuzzy: true).count == 1)
        try db.moveToRecentlyDeleted(rows)
        let deleted = try db.loadAllMessages()
        precondition(deleted.count == 2 && deleted.allSatisfy(\.deleted))
        let copy = try db.backupDB(toBaseDirectory: root.path)
        let saved = try ChatDatabase(path: copy + "/chat.db").loadAllMessages()
        precondition(saved.count == 2 && saved.allSatisfy(\.deleted))
        let count = try db.restoreFromRecentlyDeleted(deleted)
        precondition(count == 2)
        func rejected(_ action: () throws -> Void) -> Bool {
            do { try action(); return false } catch { return true }
        }
        precondition(rejected { _ = try db.loadAllMessages(isCancelled: { true }) })
        precondition(rejected { _ = try db.restoreFromRecentlyDeleted(rows) })
        let absent = ChatDatabase(path: root.appendingPathComponent("absent.db").path)
        let failedBase = root.appendingPathComponent("failed")
        precondition(rejected { _ = try absent.backupDB(toBaseDirectory: failedBase.path) })
        let leftovers = try fm.contentsOfDirectory(atPath: failedBase.path)
        precondition(leftovers.isEmpty)
        sql("CREATE TRIGGER skip BEFORE INSERT ON chat_recoverable_message_join WHEN NEW.message_id=2 BEGIN SELECT RAISE(IGNORE); END;")
        let blocked = rejected { try db.moveToRecentlyDeleted(rows) }
        let remaining = try db.loadAllMessages()
        print("Ignored insert rejected:", blocked, "remaining:", remaining.count)
        precondition(blocked && remaining.count == 2 && remaining.allSatisfy { !$0.deleted })
        sql("DROP TRIGGER skip; UPDATE message SET guid='changed' WHERE ROWID=2;")
        precondition(rejected { try db.moveToRecentlyDeleted(rows) })
        sql("UPDATE message SET guid='b' WHERE ROWID=2;")
        try db.moveToRecentlyDeleted(rows)
        sql("CREATE TRIGGER skip BEFORE INSERT ON chat_message_join WHEN NEW.message_id=2 BEGIN SELECT RAISE(IGNORE); END;")
        precondition(rejected { _ = try db.restoreFromRecentlyDeleted(rows) })
        let final = try db.loadAllMessages()
        precondition(final.count == 2 && final.allSatisfy(\.deleted))
        sql("UPDATE message SET date=-9223372036854775808 WHERE ROWID=1;")
        _ = try db.loadAllMessages()
        print("PASS search, WAL backup, delete, restore, stale identity, rollback in both directions and extreme timestamps")
    }
}
