part of 'book_version_prototype.dart';

const _applicationId = 0x5a505630;
const _versionSchema = [
  '''CREATE TABLE IF NOT EXISTS bases(
    id TEXT PRIMARY KEY,domain TEXT NOT NULL,book TEXT NOT NULL)''',
  '''CREATE TABLE IF NOT EXISTS blocks(
    domain TEXT NOT NULL,hash TEXT NOT NULL,body TEXT NOT NULL,
    PRIMARY KEY(domain,hash))''',
  '''CREATE TABLE IF NOT EXISTS chapters(
    base TEXT NOT NULL REFERENCES bases(id),id TEXT NOT NULL,
    ordinal INTEGER NOT NULL,source TEXT NOT NULL,evidence TEXT,
    available INTEGER NOT NULL CHECK(available IN(0,1)),
    PRIMARY KEY(base,id),UNIQUE(base,ordinal))''',
  '''CREATE TABLE IF NOT EXISTS paragraphs(
    base TEXT NOT NULL,chapter TEXT NOT NULL,id TEXT NOT NULL,
    ordinal INTEGER NOT NULL,block TEXT NOT NULL,
    PRIMARY KEY(base,chapter,id),UNIQUE(base,chapter,ordinal),
    FOREIGN KEY(base,chapter) REFERENCES chapters(base,id))''',
  '''CREATE TABLE IF NOT EXISTS revisions(
    id TEXT PRIMARY KEY,base TEXT NOT NULL REFERENCES bases(id),
    parent TEXT REFERENCES revisions(id))''',
  '''CREATE TABLE IF NOT EXISTS branches(
    id TEXT PRIMARY KEY,base TEXT NOT NULL REFERENCES bases(id),
    fork_revision TEXT REFERENCES revisions(id),
    head TEXT REFERENCES revisions(id),name TEXT NOT NULL,fork_chapter TEXT)''',
  '''CREATE TABLE IF NOT EXISTS patches(
    revision TEXT NOT NULL REFERENCES revisions(id),chapter TEXT NOT NULL,
    paragraph TEXT NOT NULL,block TEXT NOT NULL,expected TEXT NOT NULL,
    PRIMARY KEY(revision,chapter,paragraph)) WITHOUT ROWID''',
];
