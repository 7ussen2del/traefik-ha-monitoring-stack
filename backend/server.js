require('dotenv').config();

const path = require('path');
const express = require('express');
const pool = require('./db');
const redisClient = require('./redisClient');

const CACHE_KEY = 'tasks:all';
const CACHE_TTL = 60;

const app = express();
const PORT = Number(process.env.PORT) || 3000;

app.use(express.json());
app.use(express.static(path.join(__dirname, '..', 'frontend')));

async function invalidateTasksCache() {
  if (!redisClient.isReady) return;
  try {
    await redisClient.del(CACHE_KEY);
  } catch (err) {
    console.error('Redis DEL error:', err.message);
  }
}

app.get('/internal/verify-key', (req, res) => {
  const apiKey = req.headers['x-api-key'];
  if (apiKey && apiKey === process.env.API_KEY) {
    return res.sendStatus(200);
  }
  return res.status(401).json({ error: 'Invalid or missing API Key' });
});

app.get('/api/health', async (req, res) => {
  try {
    await pool.query('SELECT 1');
    res.json({
      status: 'ok',
      database: 'connected',
      redis: redisClient.isReady ? 'connected' : 'disconnected',
    });
  } catch (error) {
    res.status(500).json({
      status: 'error',
      database: 'disconnected',
      redis: redisClient.isReady ? 'connected' : 'disconnected',
      message: error.message,
    });
  }
});

app.get('/api/tasks', async (req, res, next) => {
  try {
    if (redisClient.isReady) {
      try {
        const cachedTasks = await redisClient.get(CACHE_KEY);
        if (cachedTasks) {
          res.set('X-Cache', 'HIT');
          return res.json(JSON.parse(cachedTasks));
        }
      } catch (err) {
        console.error('Redis GET error:', err.message);
      }
    }

    const [rows] = await pool.query(
      'SELECT id, title, completed FROM tasks ORDER BY id ASC'
    );

    if (redisClient.isReady) {
      try {
        await redisClient.set(CACHE_KEY, JSON.stringify(rows), { EX: CACHE_TTL });
      } catch (err) {
        console.error('Redis SET error:', err.message);
      }
    }

    res.set('X-Cache', 'MISS');
    res.json(rows);
  } catch (error) {
    next(error);
  }
});

app.post('/api/tasks', async (req, res, next) => {
  try {
    const title = typeof req.body.title === 'string' ? req.body.title.trim() : '';

    if (!title) {
      return res.status(400).json({ error: 'Title is required.' });
    }
    if (title.length > 255) {
      return res.status(400).json({ error: 'Title must be 255 characters or fewer.' });
    }

    const [result] = await pool.query(
      'INSERT INTO tasks (title, completed) VALUES (?, FALSE)',
      [title]
    );

    const [rows] = await pool.query(
      'SELECT id, title, completed FROM tasks WHERE id = ?',
      [result.insertId]
    );

    await invalidateTasksCache();
    res.status(201).json(rows[0]);
  } catch (error) {
    next(error);
  }
});

app.put('/api/tasks/:id', async (req, res, next) => {
  try {
    const id = Number(req.params.id);
    const { completed } = req.body;

    if (!Number.isInteger(id) || id < 1) {
      return res.status(400).json({ error: 'Invalid task id.' });
    }
    if (typeof completed !== 'boolean') {
      return res.status(400).json({ error: 'The "completed" field must be true or false.' });
    }

    const [result] = await pool.query(
      'UPDATE tasks SET completed = ? WHERE id = ?',
      [completed, id]
    );

    if (result.affectedRows === 0) {
      return res.status(404).json({ error: 'Task not found.' });
    }

    const [rows] = await pool.query(
      'SELECT id, title, completed FROM tasks WHERE id = ?',
      [id]
    );

    await invalidateTasksCache();
    res.json(rows[0]);
  } catch (error) {
    next(error);
  }
});

app.delete('/api/tasks/:id', async (req, res, next) => {
  try {
    const id = Number(req.params.id);

    if (!Number.isInteger(id) || id < 1) {
      return res.status(400).json({ error: 'Invalid task id.' });
    }

    const [result] = await pool.query('DELETE FROM tasks WHERE id = ?', [id]);

    if (result.affectedRows === 0) {
      return res.status(404).json({ error: 'Task not found.' });
    }

    await invalidateTasksCache();
    res.status(204).send();
  } catch (error) {
    next(error);
  }
});

app.use('/api', (req, res) => {
  res.status(404).json({ error: 'API route not found.' });
});

app.use((error, req, res, next) => {
  console.error(error);
  res.status(500).json({ error: 'Something went wrong on the server.' });
});

app.listen(PORT, () => {
  console.log(`Server running at http://localhost:${PORT}`);
  console.log('API health check: http://localhost:' + PORT + '/api/health');
});
