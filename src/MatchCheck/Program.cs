using System.Data;
using Microsoft.Data.SqlClient;
using Npgsql;

// CI sets CRM_CONNECTION_STRING (SQL login on Linux), local runs fall back to Windows login
string CrmConnectionString = Environment.GetEnvironmentVariable("CRM_CONNECTION_STRING") ?? "Server=localhost;Database=SyncCrm;Integrated Security=true;TrustServerCertificate=true";
const string BillingConnectionString = "Host=localhost;Database=billing;Username=postgres";
const int SplitInto = 10;
const long RowCompareLimit = 1000;

string[] fieldNames =
{
    "customer_name", "phone_number", "website_url", "address_line1", "address_line2",
    "postal_code", "credit_limit", "is_on_credit_hold", "payment_days"
};

using SqlConnection crm = new SqlConnection(CrmConnectionString);
using NpgsqlConnection billing = new NpgsqlConnection(BillingConnectionString);
crm.Open();
billing.Open();

HashSet<int> held = GetHeldCustomers();
int segmentChecks = 0;
int rowsCompared = 0;
int mismatches = 0;
int heldFound = 0;

// start straight at 10 segments over the ID range both sides cover
(long MinID, long MaxID) crmRange = CrmIdRange();
(long MinID, long MaxID) billingRange = BillingIdRange();
long from = Math.Min(crmRange.MinID, billingRange.MinID);
long to = Math.Max(crmRange.MaxID, billingRange.MaxID) + 1;
// both tables empty = nothing to check
if (from < to)
{
    Narrow(from, to);
}

Console.WriteLine($"segment checks {segmentChecks}, rows compared {rowsCompared}, mismatches {mismatches}, held by conflict {heldFound}");
if (mismatches > 0)
{
    Environment.ExitCode = 1;
}

void CheckRange(long from, long to)
{
    // both databases hash at the same time, each on its own connection
    Task<Segment> crmTask = Task.Run(() => CrmSegment(from, to));
    Task<Segment> billingTask = Task.Run(() => BillingSegment(from, to));
    Task.WaitAll(crmTask, billingTask);
    segmentChecks += 2;

    if (SameSegment(crmTask.Result, billingTask.Result))
    {
        return;
    }
    Narrow(from, to);
}

// small enough: compare rows, else split and check each piece
void Narrow(long from, long to)
{
    if (to - from <= RowCompareLimit)
    {
        CompareRows(from, to);
        return;
    }

    long size = (to - from + SplitInto - 1) / SplitInto;
    for (long start = from; start < to; start += size)
    {
        CheckRange(start, Math.Min(start + size, to));
    }
}

bool SameSegment(Segment crmSegment, Segment billingSegment)
{
    return crmSegment.RowTotal == billingSegment.RowTotal && crmSegment.Checksum == billingSegment.Checksum;
}

Segment CrmSegment(long from, long to)
{
    using SqlCommand command = new SqlCommand("sync.CheckSegment", crm);
    command.CommandType = CommandType.StoredProcedure;
    command.Parameters.Add("@FromID", SqlDbType.BigInt).Value = from;
    command.Parameters.Add("@ToID", SqlDbType.BigInt).Value = to;
    using SqlDataReader reader = command.ExecuteReader();
    reader.Read();
    return ReadSegment(reader);
}

Segment BillingSegment(long from, long to)
{
    using NpgsqlCommand command = new NpgsqlCommand("SELECT * FROM check_segment(@from, @to)", billing);
    command.Parameters.AddWithValue("from", from);
    command.Parameters.AddWithValue("to", to);
    using NpgsqlDataReader reader = command.ExecuteReader();
    reader.Read();
    return ReadSegment(reader);
}

(long MinID, long MaxID) CrmIdRange()
{
    using SqlCommand command = new SqlCommand("sync.GetIdRange", crm);
    command.CommandType = CommandType.StoredProcedure;
    using SqlDataReader reader = command.ExecuteReader();
    reader.Read();
    return ReadIdRange(reader);
}

(long MinID, long MaxID) BillingIdRange()
{
    using NpgsqlCommand command = new NpgsqlCommand("SELECT * FROM get_id_range()", billing);
    using NpgsqlDataReader reader = command.ExecuteReader();
    reader.Read();
    return ReadIdRange(reader);
}

(long MinID, long MaxID) ReadIdRange(IDataRecord record)
{
    // empty table: values set so Math.Min/Max ignore this side
    if (record.IsDBNull(0))
    {
        return (long.MaxValue, long.MinValue);
    }
    return (Convert.ToInt64(record.GetValue(0)), Convert.ToInt64(record.GetValue(1)));
}

Segment ReadSegment(IDataRecord record)
{
    long rowTotal = Convert.ToInt64(record.GetValue(0));
    if (rowTotal == 0)
    {
        // empty range: min/max set so Math.Min/Max ignore this side
        return new Segment(0, long.MaxValue, long.MinValue, "");
    }
    return new Segment(rowTotal, Convert.ToInt64(record.GetValue(1)), Convert.ToInt64(record.GetValue(2)), record.GetString(3));
}

// both lists come sorted by ID, so one pass side by side
void CompareRows(long from, long to)
{
    using SqlCommand crmCommand = new SqlCommand("sync.GetCheckRows", crm);
    crmCommand.CommandType = CommandType.StoredProcedure;
    crmCommand.Parameters.Add("@FromID", SqlDbType.BigInt).Value = from;
    crmCommand.Parameters.Add("@ToID", SqlDbType.BigInt).Value = to;

    using NpgsqlCommand billingCommand = new NpgsqlCommand("SELECT * FROM get_check_rows(@from, @to)", billing);
    billingCommand.Parameters.AddWithValue("from", from);
    billingCommand.Parameters.AddWithValue("to", to);

    using SqlDataReader crmRows = crmCommand.ExecuteReader();
    using NpgsqlDataReader billingRows = billingCommand.ExecuteReader();
    bool hasCrm = crmRows.Read();
    bool hasBilling = billingRows.Read();

    while (hasCrm || hasBilling)
    {
        int crmID = int.MaxValue;
        if (hasCrm)
        {
            crmID = crmRows.GetInt32(0);
        }
        int billingID = int.MaxValue;
        if (hasBilling)
        {
            billingID = billingRows.GetInt32(0);
        }

        if (crmID < billingID)
        {
            Report(crmID, "missing in billing");
            hasCrm = crmRows.Read();
            continue;
        }
        if (billingID < crmID)
        {
            Report(billingID, "missing in crm");
            hasBilling = billingRows.Read();
            continue;
        }

        rowsCompared++;
        string differentFields = DifferentFields(crmRows, billingRows);
        if (differentFields.Length > 0)
        {
            Report(crmID, "different: " + differentFields);
        }
        hasCrm = crmRows.Read();
        hasBilling = billingRows.Read();
    }
}

string DifferentFields(IDataRecord crmRow, IDataRecord billingRow)
{
    List<string>? different = null;
    for (int i = 0; i < fieldNames.Length; i++)
    {
        if (crmRow.GetString(i + 1) != billingRow.GetString(i + 1))
        {
            different ??= new List<string>();
            different.Add(fieldNames[i]);
        }
    }
    if (different == null)
    {
        return "";
    }
    return string.Join(", ", different);
}

void Report(int customerID, string problem)
{
    if (held.Contains(customerID))
    {
        heldFound++;
        Console.WriteLine($"held by conflict {customerID}: {problem}");
        return;
    }
    mismatches++;
    Console.WriteLine($"{customerID}: {problem}");
}

HashSet<int> GetHeldCustomers()
{
    using NpgsqlCommand command = new NpgsqlCommand("SELECT customer_id FROM get_held_customers()", billing);
    using NpgsqlDataReader reader = command.ExecuteReader();
    HashSet<int> result = new HashSet<int>();
    while (reader.Read())
    {
        result.Add(reader.GetInt32(0));
    }
    return result;
}

readonly record struct Segment(long RowTotal, long MinID, long MaxID, string Checksum);