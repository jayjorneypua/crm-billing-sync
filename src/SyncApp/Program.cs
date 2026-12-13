using System.Data;
using Microsoft.Data.SqlClient;
using Npgsql;
using NpgsqlTypes;

const string CrmConnectionString = "Server=localhost;Database=SyncCrm;Integrated Security=true;TrustServerCertificate=true";
const string BillingConnectionString = "Host=localhost;Database=billing;Username=postgres";

using NpgsqlConnection billing = new NpgsqlConnection(BillingConnectionString);
billing.Open();

// where did we stop last time (NULL = never synced = full load)
long? since = GetWatermark(billing);

(long To, string? Changes) batch;
try
{
    batch = GetCrmChanges(since);
}
catch (SqlException ex) when (ex.Number == 50001)
{
    // change tracking history was cleaned up, start over with a full load
    Console.WriteLine("history gone, doing a full load");
    since = null;
    batch = GetCrmChanges(null);
}

// upsert + watermark move happen in one function call = one transaction
using (NpgsqlCommand apply = new NpgsqlCommand("SELECT apply_customers(@changes, @to)", billing))
{
    NpgsqlParameter changesParam = apply.Parameters.Add("changes", NpgsqlDbType.Jsonb);
    if (batch.Changes == null)
    {
        changesParam.Value = DBNull.Value;
    }
    else
    {
        changesParam.Value = batch.Changes;
    }
    apply.Parameters.Add("to", NpgsqlDbType.Bigint).Value = batch.To;
    apply.ExecuteNonQuery();
}

string sinceText = "full load";
if (since.HasValue)
{
    sinceText = since.Value.ToString();
}
Console.WriteLine($"crm_to_billing done: since {sinceText}, to {batch.To}");

long? GetWatermark(NpgsqlConnection connection)
{
    using NpgsqlCommand command = new NpgsqlCommand("SELECT get_watermark('crm_to_billing')", connection);
    object? result = command.ExecuteScalar();
    if (result == null || result == DBNull.Value)
    {
        return null;
    }
    return Convert.ToInt64(result);
}

(long To, string? Changes) GetCrmChanges(long? sinceVersion)
{
    using SqlConnection crm = new SqlConnection(CrmConnectionString);
    crm.Open();

    using SqlCommand command = new SqlCommand("sync.GetCustomerChanges", crm);
    command.CommandType = CommandType.StoredProcedure;

    SqlParameter sinceParam = command.Parameters.Add("@Since", SqlDbType.BigInt);
    if (sinceVersion.HasValue)
    {
        sinceParam.Value = sinceVersion.Value;
    }
    else
    {
        sinceParam.Value = DBNull.Value;
    }

    SqlParameter toParam = command.Parameters.Add("@To", SqlDbType.BigInt);
    toParam.Direction = ParameterDirection.Output;

    SqlParameter changesParam = command.Parameters.Add("@Changes", SqlDbType.NVarChar, -1);
    changesParam.Direction = ParameterDirection.Output;

    command.ExecuteNonQuery();

    string? changes = null;
    if (changesParam.Value != DBNull.Value)
    {
        changes = (string)changesParam.Value;
    }
    return ((long)toParam.Value, changes);
}