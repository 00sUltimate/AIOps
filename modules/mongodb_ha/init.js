// Run locally on each host. Only the first DNS name may initiate an empty set.
// Read credentials from a protected file, never from mongosh command arguments.
const fs = require('fs')
const config = JSON.parse(fs.readFileSync(process.env.MONGO_HA_CONFIG || '/run/mongodb-ha/init.json', 'utf8'))
const { members, position, auth } = config
const wc = { w: 'majority', wtimeout: 10000 }

function connectAdmin(host) {
    return new Mongo('mongodb://' + host + '/?directConnection=true&serverSelectionTimeoutMS=3000').getDB('admin')
}

function ensureUser(admin, user, roles) {
    const existing = admin.getUser(user)
    if (!existing) {
        admin.createUser({ user, pwd: auth[user], roles }, wc)
    } else if (existing.roles.length !== roles.length ||
        !roles.every(r => existing.roles.some(e => e.db === r.db && e.role === r.role))) {
        throw new Error('Unexpected MongoDB user roles')
    }
}

function configure() {
    const admin = connectAdmin('127.0.0.1:' + members[position].split(':')[1])
    const hello = admin.hello()
    if (!hello.setName) {
        if (!hello.isreplicaset || position !== 0) throw new Error('Waiting for rs0')
        // Fail closed if a peer is unreachable or has already joined a set.
        for (const host of members) {
            const peer = connectAdmin(host).hello()
            if (peer.setName || !peer.isreplicaset) throw new Error('Unsafe to initiate')
        }
        const result = admin.runCommand({ replSetInitiate: {
            _id: 'rs0', members: members.map((host, _id) => ({ _id, host }))
        } })
        if (!result.ok) throw new Error('Replica set initiation failed')
        throw new Error('Waiting for first election')
    }
    if (hello.setName !== 'rs0' || hello.me !== members[position] ||
        hello.hosts.length !== 3 || !members.every(host => hello.hosts.includes(host))) {
        throw new Error('Unexpected replica set membership')
    }
    if (!hello.isWritablePrimary) {
        // Retry until the elected primary has created and replicated the accounts.
        if (!hello.secondary || !admin.auth('monitor', auth.monitor).ok) throw new Error('Waiting for users')
        return
    }
    try {
        if (!admin.auth('admin', auth.admin).ok) throw new Error('Admin authentication failed')
    } catch (error) {
        // The localhost exception permits only the very first user creation.
        admin.createUser({ user: 'admin', pwd: auth.admin, roles: [{ role: 'root', db: 'admin' }] }, wc)
        if (!admin.auth('admin', auth.admin).ok) throw new Error('Admin authentication failed')
    }
    ensureUser(admin, 'monitor', [{ role: 'clusterMonitor', db: 'admin' }, { role: 'read', db: 'local' }])
    const logs = admin.getSiblingDB('logs')
    if (!logs.getCollectionNames().includes('events')) logs.createCollection('events')
    const role = admin.getRole('logAppender', { showPrivileges: true })
    if (!role) {
        admin.createRole({
            role: 'logAppender',
            privileges: [{ resource: { db: 'logs', collection: 'events' }, actions: ['insert'] }],
            roles: []
        }, wc)
    } else {
        const p = role.privileges[0]
        if (role.roles.length || role.privileges.length !== 1 || p.resource.db !== 'logs' ||
            p.resource.collection !== 'events' || p.actions.length !== 1 || p.actions[0] !== 'insert') {
            throw new Error('Unexpected log writer privileges')
        }
    }
    ensureUser(admin, 'logger', [{ role: 'logAppender', db: 'admin' }])
}

try {
    configure()
    print('MongoDB member initialized')
} catch (error) {
    // Never print a server response that could contain a createUser payload.
    print('MongoDB member not ready, code ' + (error.code || error.name))
    quit(1)
}
